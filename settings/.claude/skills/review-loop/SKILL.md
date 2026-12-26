---
name: 自動來回 code review
description: '自動來回 code review——開獨立的唯讀 reviewer 審目前的修改，逐條評估要修正、駁回或留給你決定，修正後再審，跑完指定輪數（預設 2）產出總結報告。加 --review-only 只審不改。不會 commit、push。'
argument-hint: '[輪數] [--review-only] [--reviewer prompt|code-review] [--level low|medium|high|xhigh|max] [--repo DIR] [--base REV] [--path PATHSPEC] [--read-dir DIR]'
disable-model-invocation: true
---

# review-loop

對目前的修改做「review → 評估 → 修正」，跑指定輪數，最後產出報告。你（執行這個 skill 的 session）是**作者**；reviewer 是用 `claude` CLI 另外開的唯讀 process，看不到這個對話。

前置需求：`claude` CLI、`jq`。缺少時 script 會停下來說明，把訊息轉告使用者，不要自行安裝。

## 參數

使用者給的參數：`$ARGUMENTS`

| 參數 | 預設 | 說明 |
|---|---|---|
| `輪數` | 2（`--review-only` 時 1） | review 的總輪數。超過 5 時先跟使用者確認（每輪都是一次完整的 review，輪數就是成本上限） |
| `--review-only` | 不加 | 逐條評估但**不修改任何檔案、不跑測試**。見「純 review 模式」 |
| `--reviewer` | 專案設定，沒有就 `prompt` | `prompt`：用這個 skill 的 reviewer 指示，較快、較省。`code-review`：reviewer 改執行 Claude Code 內建的 `/code-review`，較慢、較貴，找得較廣。使用者問怎麼選時，讀 `${CLAUDE_SKILL_DIR}/references/project-setup.md` |
| `--level` | `medium` | 只用在 `--reviewer code-review`：`low`、`medium`、`high`、`xhigh`、`max`。`max` 只在使用者明確指定時用。不支援 `ultra` |
| `--repo` | 專案設定，沒有就目前目錄所在的 repo | 要 review 的 git repo。資料夾有自己的 `.git`（巢狀的獨立 repo）時一定要用這個：在外層 repo 用 `--path` 看不到裡面的修改 |
| `--base` | 專案設定，沒有就 `HEAD` | diff 從這個 rev 算到**工作目錄**（含未 commit 的修改、未追蹤的檔案）。`HEAD` 就是「還沒 commit 的修改」。不接受 `A..B` |
| `--path` | 專案設定，沒有就整個 repo | 只 review 這些路徑，可以給多個。相對於 `--repo` 的根目錄 |
| `--read-dir` | 專案設定，沒有就不加 | reviewer 額外可以讀的資料夾，例如被測的 app 在另一個 repo。`--repo` 是巢狀 repo 時，最近一層外層 repo 會自動加入；外層是家目錄時不會（script 會提示） |

## 純 review 模式（`--review-only`）

跟一般流程的差別：

- **不修改任何檔案、不跑測試**：跳過 2.3，其餘照常。
- **評估時把 `fix` 換成 `suggest`（建議修正）**：問題成立、不在「不自動修清單」，但這次不改。寫出改哪裡、怎麼改，讓使用者之後可以直接照做。
- **可以指定多輪**：每輪看同一份程式碼，ledger 會要 reviewer 不重提，所以後面的輪次會轉往找新的問題。
- **提前結束的條件**（取代 2.5 的第二條）：這一輪沒有新的 `suggest`、也沒有新的 `user`。
- **報告**：見第 3 節標註「純 review」的部分。

## 1. 準備

1. **讀專案設定**：在專案的 `CLAUDE.md`（或 `AGENTS.md`）找「Review loop」段落；有 `--repo` 時也看那個 repo 自己的，兩邊都有時以 repo 的為準。取得範圍、重點、測試指令、不自動修清單、reviewer。沒有這個段落就用預設，並在報告裡註明「專案沒有設定」。使用者想新增設定時，格式見 `${CLAUDE_SKILL_DIR}/references/project-setup.md`。
2. **確認範圍**：在 `--repo` 的根目錄跑 `git diff --stat {base}` 加上未追蹤的檔案，跟使用者說一行「這次 review 的範圍：N 個檔案；reviewer：{prompt 或 code-review（等級）}」，不用等回覆。範圍是空的就停下來說明。
3. **建立 run 目錄**：`${TMPDIR:-/tmp}/review-loop/{repo 名稱}-{YYYYmmdd-HHMMSS}/`（在專案外，不會被 commit）。
4. 把專案的 review 重點寫進 `{run 目錄}/focus.md`（沒有就不建）。reviewer 會讀到 repo 自己的 `CLAUDE.md`，但讀不到團隊共用設定；跟這次修改有關的團隊規則（例如架構事實）也摘進來。
5. 記下開始時 `--repo` 的 `git status --short`，之後用來判斷哪些檔案是這個流程改的。

### 不自動修清單

專案有設定就照專案的；沒有就用下面這份。清單內的問題一律「留給使用者」：

- 範圍以外的檔案：`--repo` 以外、或 `--path` 以外
- 依賴與設定：套件清單（`package.json`、`go.mod`、`composer.json` 等）、lock 檔、`config/`、`.env*`、CI 設定
- 改變對外的行為或介面：API 欄位、DB schema、公開 method 的簽名
- 對「程式應該怎麼做」有爭議的判斷（規格、商業規則）
- 刪除檔案

## 2. 每一輪

### 2.1 開 reviewer

```bash
"${CLAUDE_SKILL_DIR}/scripts/review.sh" --run-dir {run 目錄} --round {N} --base {rev} [--repo {資料夾}] [--path {p}]... [--read-dir {d}]... [--reviewer prompt|code-review] [--level {等級}]
```

- 一輪可能要好幾分鐘：放到背景執行，等它結束，不要輪詢。
- 結果在 `{run 目錄}/round-{N}.review.json`。script 失敗就停下來，把錯誤訊息告訴使用者，不要改用別的方式 review。
- script 印出以 ⚠ 開頭的提示時，跟使用者說明，必要時調整參數重跑。
- script 因為「reviewer 執行期間工作目錄有變動」而停下來時：停下來告訴使用者，用 `git status`、`git diff` 一起檢查，**不要把這些變動當成自己的修改，也不要自己退回**。
- **script 印出「review 不完整」時**（被擋下的操作在 `round-{N}.denied.txt`）：被擋的是 review 需要的程式碼時，停下來告訴使用者，建議加 `--read-dir` 重跑這一輪；使用者要繼續時，在報告摘要寫明哪一輪、哪些路徑讀不到。

### 2.2 逐條評估

讀 `round-{N}.review.json`，每條都先**讀原始碼確認**，再分成三類：

| 分類 | 條件 | 要寫的 |
|---|---|---|
| `fix` 修正 | 問題成立，而且不在「不自動修清單」 | 改了什麼 |
| `reject` 駁回 | 問題不成立 | **證據**：位置加上證明它不成立的程式碼片段。拿不出證據就不能駁回 |
| `user` 留給使用者 | 涉及取捨、規格判斷、在不自動修清單內，或你拿不準 | 選項（至少兩個）、你的建議、影響範圍 |

- **拿不準就歸 `user`，不歸 `reject`**：你是寫這段程式的人，容易替自己辯護。
- 重提的問題（summary 開頭是「重提 R…」）：有新證據就重新評估，沒有就照原本的分類，`reason` 寫「重提，無新證據」。
- 同一個問題的多個位置可以合併成一筆。

### 2.3 修正與驗證

1. 改 `fix` 的問題。只改那個問題需要的地方，不順手重構。
2. 在 `--repo` 的根目錄跑專案設定的**測試指令**。沒有設定就找專案明顯的測試方式（README、`CLAUDE.md`）；找不到就不要自己發明，`verified` 寫「未驗證：專案沒有設定測試指令」。
3. 測試沒過：修到過，但不能靠改測試來通過。修不好就把那條改成 `user`，撤回那條的修改，`reason` 寫明卡在哪裡。

### 2.4 寫入 ledger

更新 `{run 目錄}/ledger.json`（JSON 陣列，整份重寫），每條一筆：

```json
{
  "id": "R1-03",
  "round": 1,
  "file": "src/OrderService.php",
  "location": "OrderService::cancel()",
  "category": "bug | missing-coverage | security | rule | maintainability",
  "severity": "medium",
  "summary": "一句話描述問題",
  "failure_scenario": "什麼輸入或狀態下會出錯",
  "decision": "fix | suggest | reject | user",
  "reason": "評估理由；reject 必須附證據",
  "fix": "改了什麼（fix）；建議的改法（suggest）",
  "verified": "測試結果的結論行（fix）",
  "options": ["選項 A：…", "選項 B：…"],
  "recommendation": "建議哪個、為什麼（user）"
}
```

- `id` 是 `R{輪次}-{兩位數序號}`。
- 每輪結束跟使用者說一行：「第 N 輪：修正 a、駁回 b、留給使用者 c」（純 review 是「建議修正 a、…」）。

### 2.5 要不要下一輪

- 跑完指定輪數 → 結束。
- 這一輪沒有 `fix`、也沒有新的 `user` → 提前結束。
- 否則開下一輪，範圍不變（含這一輪的修正）。

## 3. 總結報告

只根據 ledger 產出（輪數多時對話會被壓縮）。寫到 `{run 目錄}/report.md`，並在對話裡顯示全文：

1. **摘要**：跑了幾輪（設定幾輪）、為什麼結束、reviewer、範圍（repo、base、path）、各類幾條、總費用（各輪 script 印出的費用加總）、**review 是否完整**。
2. **問題總表**：每條一列：`id`、檔案與位置、問題、處理結果（已修正 / 駁回及理由 / 留給使用者）。
3. **修正後的測試結果**：測試指令與原始輸出的結論行，不要只寫「通過」。
4. **留給使用者決定**：每條附選項、建議、影響範圍，寫清楚到不用回頭翻 ledger。
5. **交接**：這個流程改了哪些檔案（對照開始時的 `git status`）、刻意不改的點。最後一輪有修正時，寫明**那些修正沒有再經過 review**。

純 review：摘要寫明「純 review，沒有修改檔案」；總表的處理結果是建議修正 / 駁回及理由 / 留給使用者；第 3 節換成**建議修正**，每條附改法；交接只寫刻意不改的點，並確認 `git status` 跟開始時一樣。

最後告訴使用者 run 目錄的完整路徑。

---

## 貫穿全程的規則

以下規則在整個流程中持續有效，報告產出之後也是：

- **不 commit、不 push。** 報告出來後由使用者決定
- **撤回修改只能用編輯工具改回自己這次的修改**，不能用 `git checkout`、`git restore`、`git stash`、`git reset`：
  範圍內常有使用者還沒 commit 的修改，會一起被清掉而且無法復原。退不乾淨就停下來告訴使用者
- **報告、ledger、對話都不能帶出金鑰、密碼、token、連線字串、個資的值**，只寫名稱。引用設定檔或常數那一行時特別容易漏
- **位置寫 `Class::method()`、function 名稱、key 或案例 ID，不寫行號**：下一輪修正後行號就會移位。
  `code-review` 的結果常寫行號，寫進 ledger 時要轉換
- ledger 與報告的文字一律用使用者使用的語言（reviewer 的結果可能是英文），引用的原文照原樣
