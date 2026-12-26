# review-loop — 設計說明

> 給維護者看的，**不要從 `SKILL.md` 連結這個檔案**。
> 沒有被連結的檔案不會被讀取，所以這些說明完全不佔 context。

## 來源

移植自 `ai-team-playbook` 的 `skills/review-loop`（commit `f6d2b87`）。兩邊各自維護，不會自動同步。
移植時的差異：

- playbook 的 `conventions/`（commit、code-references、secrets）在這裡不存在，用到的規則濃縮進 `SKILL.md` 的「貫穿全程的規則」
- playbook README 的專案設定範例與 reviewer 比較，移到 `references/project-setup.md`
- `scripts/review.sh` 的 review 邏輯沒有改，只拿掉 codex 的分支與 mr-review 的註解

## 叫用模式

設 `disable-model-invocation: true`：每次執行都會另外開 process、產生費用，而且一般模式會直接改檔案、中間沒有確認閘門。
開放口語觸發的話，一句「幫我 review 一下」就會進到自動修正。

## 沒有設 `allowed-tools`

流程會用到 git，但預先核准 `Bash(git *)` 會連 `git push`、`git reset` 一起免確認，跟這個 skill 的禁令相反。

## 跟內建 `/code-review` 的差別

`/code-review` 是審一次；這個是「審 → 評估 → 修 → 再審」的迴圈，加上 ledger 與報告。
`--reviewer code-review` 就是把內建的那個當成迴圈裡的 reviewer。

`review.sh` 從 stream 輸出裡取 `code-review` skill 的結果，依賴 Claude Code 的內部輸出格式，
**升級後最可能壞的是這裡**。取不到時 script 會直接失敗，不會回報成「沒有問題」。

已知情況（Claude Code 2.1.352）：`--model haiku` 搭配 `code-review --level low` 時，skill 用純文字回報、
沒有呼叫 `StructuredOutput`，script 因此失敗；同一份 diff 用預設 model 正常。

## 檔案

`reviewer-prompt.md`、`code-review-prompt.md`、`output-format.md` 是 `review.sh` 組 prompt 用的範本，
給 reviewer 讀，不是給執行 skill 的 session 讀，所以 `SKILL.md` 沒有指路。
改 `output-format.md` 的欄位時，`review.sh` 裡的 JSON schema 要一起改。

執行時才代入的值用 `{...}`，不用角括號：後者會被 `/onboard` 當成還沒填的佔位符。
