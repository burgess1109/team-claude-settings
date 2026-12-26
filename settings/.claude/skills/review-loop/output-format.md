## 輸出

結果是 `{"findings": [...]}`（格式由 script 的 JSON schema 固定），沒有問題就回傳空陣列。每條的欄位：

| 欄位 | 內容 |
|---|---|
| `category` | `bug`（邏輯錯誤、預期值與實際行為不符）、`missing-coverage`（少了該有的處理或案例、測試沒覆蓋到的分支）、`security`、`rule`（與專案規則不符）、`maintainability`（重複、命名或註解誤導） |
| `file` | 相對 repo 根目錄的路徑；`missing-coverage` 填最相關的檔案（例如要補案例的文件或 fixture） |
| `location` | `Class::method()` 或 function 名稱；不在 method 裡就寫 key 或常數名稱；文件、表格寫案例 ID 或標題。**不寫行號、列號**（改一行就會移位） |
| `severity` | `high`（會出錯、有安全問題，或漏掉會讓測試誤判的主要分支）、`medium`（特定情況出錯）、`low`（可維護性） |
| `summary` | 一句話描述問題 |
| `failure_scenario` | 什麼輸入或狀態下、會發生什麼；`missing-coverage` 寫 app 在什麼情況下會走到沒被照顧的路徑、結果是什麼，並指出 app 程式碼的位置當根據 |
| `suggestion` | 建議的改法（選填） |

- 用 repo 的 `CLAUDE.md` 指定的語言寫；沒有指定就用繁體中文。
- 引用程式碼時，**不能帶出金鑰、密碼、salt、token、個資的值**，只寫名稱。
