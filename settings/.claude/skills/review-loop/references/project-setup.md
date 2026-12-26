# 專案設定與 reviewer 的選擇

## 專案設定（選填）

在專案的 `CLAUDE.md`（或 `AGENTS.md`）加這個段落，用不到的項目不寫：

```markdown
## Review loop

- 範圍：`--repo tests/cron`、`--base v1.4.2`（只看部分資料夾時加 `--path`）
- 重點：review 要優先看什麼
- 測試指令：修正後要跑什麼才算完成
- 不自動修：哪些檔案或哪類改動要留給人決定（會取代預設清單，不是附加）
- reviewer：prompt（或 code-review，並寫等級）
```

最值得寫的是「測試指令」與「重點」：沒有測試指令時，修正可能無法驗證；重點會優先於 reviewer 的通用順序。

## 選擇 reviewer

| | `prompt`（預設） | `code-review` |
|---|---|---|
| 是什麼 | 這個 skill 自己的 `reviewer-prompt.md` | Claude Code 內建的 `/code-review`，用 `--level` 指定等級 |
| 偏重 | 專案的 review 重點；對照實際程式碼找漏掉的分支或案例。問題少而集中 | 通用的 review 手法，找得較廣：邊界情況、環境差異、錯誤處理、文件與程式不一致 |
| 比較容易漏 | 低風險、零散的問題 | 較不受專案的 review 重點約束；低風險問題的比例高，評估較花時間 |
| 適合 | 每次修改後的快速 review、跑多輪 | 合併前、高風險的修改、想要第二種意見 |

費用與時間依 diff 大小和 model 而定，每輪的實際費用會列在報告摘要。
單次試用的量級：同一類大小的修改（7 個檔案），`prompt` 約 1 分鐘、$0.35；`code-review medium` 約 1.5 分鐘、$0.56。

兩種找到的問題重疊不多，重要的修改可以各跑一次。
