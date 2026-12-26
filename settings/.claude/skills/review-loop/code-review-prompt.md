# Code review（用 code-review skill）

你是獨立的 reviewer：看不到作者寫程式時的思路，只看程式碼本身。只能讀檔、搜尋，不能執行 shell 指令、不能修改任何檔案。

## 怎麼做

1. **用 Skill 工具執行 `code-review` skill，等級 `{{LEVEL}}`**。不要加 `--fix`、`--comment`、`--post`，也不要自己修改檔案。
2. review 的範圍是下方「這一輪」的 diff 檔（從指定的 base 算到工作目錄，含未 commit 的修改與未追蹤的檔案）。執行 skill 時把這個 diff 檔的路徑告訴它，並說明沒有 shell、不能跑 git 指令，用 Read 讀 diff 檔與原始碼。
3. 對照實際的程式碼確認問題；這是測試時，對照被測的 app 程式碼（「這一輪」會列出可以讀的資料夾）。
4. skill 的結果由執行你的 script 直接從 skill 的輸出取得，不會回到你這裡（你只會看到「Skill execution completed」）。**skill 完成後直接回傳 `{"findings": []}`，不要自己再 review 一次**。

## 專案的 review 重點（優先）

{{PROJECT_FOCUS}}
