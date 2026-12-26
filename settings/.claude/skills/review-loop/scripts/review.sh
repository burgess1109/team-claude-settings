#!/usr/bin/env bash
# review-loop 的一輪 review：算出 diff、組 reviewer prompt、用 CLI 開唯讀的 reviewer，把結果存到 run 目錄。
#
# 用法：
#   review.sh --run-dir <目錄> --round <N> [--repo <資料夾>] [--base <rev>] [--path <pathspec>]... \
#             [--read-dir <資料夾>]... [--reviewer prompt|code-review] [--level <等級>] [--model <model>] [--budget <USD>] \
#             [--setting-sources <sources>]
#
# --repo：要 review 的 git repo（預設是目前目錄所在的 repo）。巢狀的獨立 repo（例如 tests/cron 有自己的 .git）要用這個指定。
# script 會切到 repo 根目錄執行，--path 相對於 repo 根目錄；reviewer 也在 repo 根目錄啟動，會讀到那個 repo 的 CLAUDE.md。
# --read-dir：reviewer 額外可以讀的資料夾（例如被測的 app）。--repo 是巢狀 repo 時，最近一層外層 repo 會自動加入（家目錄除外）。
# run 目錄要放在 repo 外，或已被 ignore 的位置。
# --reviewer：prompt（預設）用 reviewer-prompt.md；code-review 讓 reviewer 執行 Claude Code 內建的 code-review skill，
#   --level 是它的等級（low|medium|high|xhigh|max，預設 medium；不支援 ultra）。兩種都用 output-format.md 的輸出格式。
# --setting-sources：傳給 claude CLI，只載入這些來源的設定（user、project、local，逗號分隔）。
#   --repo 是別人的程式時傳 user：不載入 repo 裡的 .claude/settings.json（hooks）與 CLAUDE.md。
#
# run 目錄裡會讀：
#   focus.md      專案的 review 重點（作者 session 從專案的「Review loop」段落整理，選填）
#   ledger.json   前幾輪的處理結果（作者 session 維護，選填；用來告訴 reviewer 哪些不要重提）
# 會寫：
#   round-N.diff         這一輪 review 的 diff（--base 到工作目錄，含未 commit 的修改與未追蹤的檔案）
#   round-N.prompt.md    給 reviewer 的完整 prompt
#   round-N.stream.jsonl CLI 的完整輸出（每個工具呼叫都在裡面）
#   round-N.raw.json     CLI 的最終結果（stream 的 result 那一筆）
#   round-N.review.json  reviewer 的結果（{"findings": [...]}）
#   round-N.denied.txt   reviewer 被擋下的操作（有才寫）。有內容代表這一輪 review 不完整
set -eo pipefail
# GIT_DIR、GIT_WORK_TREE 會讓 git 忽略 --repo 與目前目錄，固定指向同一個 repo
unset GIT_DIR GIT_WORK_TREE

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"

run_dir=""
round=""
repo="."
base="HEAD"
paths=()
read_dirs=()
reviewer="prompt"
level="medium"
level_set=""
model=""
budget=""
setting_sources=""

die() { echo "review.sh: $*" >&2; exit 2; }
warn() { echo "⚠ $*" >&2; }
# 選項後面一定要有值，不然 shift 2 會失敗、set -e 讓 script 沒有說明就結束
need_value() { [ $# -ge 2 ] && [ -n "$2" ] || die "$1 後面缺值"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --run-dir)  need_value "$@"; run_dir="$2"; shift 2 ;;
    --round)    need_value "$@"; round="$2"; shift 2 ;;
    --repo)     need_value "$@"; repo="$2"; shift 2 ;;
    --base)     need_value "$@"; base="$2"; shift 2 ;;
    --path)     need_value "$@"; paths+=("$2"); shift 2 ;;
    --read-dir) need_value "$@"; read_dirs+=("$2"); shift 2 ;;
    --reviewer) need_value "$@"; reviewer="$2"; shift 2 ;;
    --level)    need_value "$@"; level="$2"; level_set=1; shift 2 ;;
    --model)    need_value "$@"; model="$2"; shift 2 ;;
    --budget)   need_value "$@"; budget="$2"; shift 2 ;;
    --setting-sources) need_value "$@"; setting_sources="$2"; shift 2 ;;
    -h|--help)  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"; exit 0 ;;
    *) die "不認得的參數：$1" ;;
  esac
done

[ -n "$run_dir" ] || die "缺 --run-dir"
[ -n "$round" ] || die "缺 --round"
case "$base" in
  *..*) die "--base 只接受單一 rev（例如 tag、commit、HEAD）。diff 一律算到工作目錄，才會包含前幾輪還沒 commit 的修正" ;;
esac
case "$reviewer" in
  prompt)
    template="reviewer-prompt.md"
    [ -z "$level_set" ] || warn "--level 只用在 --reviewer code-review，這次用的是 prompt，--level 沒有作用"
    ;;
  code-review)
    template="code-review-prompt.md"
    case "$level" in low|medium|high|xhigh|max) ;; *) die "--level 只接受 low|medium|high|xhigh|max：$level" ;; esac
    ;;
  *) die "不認得的 reviewer：${reviewer}（只能用 prompt 或 code-review）" ;;
esac
command -v jq >/dev/null || die "需要 jq"
command -v claude >/dev/null || die "找不到 claude CLI"
command -v shasum >/dev/null || die "需要 shasum"

# run 目錄、--read-dir 先轉成絕對路徑，再切到 repo 根目錄
mkdir -p "$run_dir"
# pwd -P：實體路徑，才能跟 git 回傳的 repo 根目錄比對（macOS 的 $TMPDIR 本身就經過 symlink）
run_dir="$(cd "$run_dir" && pwd -P)"
abs_read_dirs=()
for d in ${read_dirs[@]+"${read_dirs[@]}"}; do
  [ -d "$d" ] || die "找不到 --read-dir：$d"
  abs_read_dirs+=("$(cd "$d" && pwd -P)")
done
[ -d "$repo" ] || die "找不到 --repo：$repo"
repo_root="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null)" || die "--repo 不在 git repo 裡：$repo"
cd "$repo_root"
git rev-parse --verify --quiet "${base}^{commit}" >/dev/null || die "找不到 --base：${base}（repo：${repo_root}）"

# run 目錄在 repo 裡又沒被 ignore 時，reviewer 寫的輸出會被當成工作目錄的變動
case "$run_dir/" in
  "$repo_root"/*) git check-ignore -q "$run_dir" || die "run 目錄在 repo 裡又沒被 ignore：${run_dir}。改放 repo 外（預設 \$TMPDIR），或加進 .gitignore" ;;
esac

# 巢狀 repo：外層的 repo 一起給 reviewer 讀（測試 repo 要對照被測的 app）。
# 只加最近一層；外層是家目錄或 / 時不加（例如用 git 管理 dotfiles），避免整個家目錄都可讀
if outer="$(git -C "$(dirname "$repo_root")" rev-parse --show-toplevel 2>/dev/null)"; then
  if [ "$outer" = "$HOME" ] || [ "$outer" = "/" ]; then
    warn "外層 repo 是 ${outer}，沒有自動加進 reviewer 可讀的範圍；需要時用 --read-dir 指定子資料夾"
  else
    abs_read_dirs+=("$outer")
    echo "reviewer 可讀的外層 repo（自動加入）：${outer}"
  fi
fi

diff_file="$run_dir/round-$round.diff"
prompt_file="$run_dir/round-$round.prompt.md"
stream_file="$run_dir/round-$round.stream.jsonl"
raw_file="$run_dir/round-$round.raw.json"
review_file="$run_dir/round-$round.review.json"
denied_file="$run_dir/round-$round.denied.txt"
rm -f "$denied_file"

# --- diff：--base 到工作目錄，加上未追蹤的檔案 ---
{
  # --no-color、--no-ext-diff：不讓使用者的 git 設定（color.diff=always、外部 diff 工具）改掉 diff 檔的內容
  git diff --no-color --no-ext-diff "$base" -- ${paths[@]+"${paths[@]}"}
  # -z：非 ASCII 檔名不會被跳脫成 "\350..."，git diff 才找得到
  git ls-files -z --others --exclude-standard -- ${paths[@]+"${paths[@]}"} | while IFS= read -r -d '' f; do
    case "$f" in
      */) warn "${f} 是巢狀的 repo，沒有算進 diff；要 review 它請用 --repo ${f%/}"; continue ;;
    esac
    rc=0
    git diff --no-color --no-ext-diff --no-index -- /dev/null "$f" || rc=$?
    [ "$rc" -le 1 ] || die "算不出未追蹤檔案的 diff：${f}（exit ${rc}）"   # exit 1 是「有差異」
  done
} > "$diff_file"

if [ ! -s "$diff_file" ]; then
  echo '{"findings":[]}' > "$review_file"
  echo "round ${round}：範圍內沒有修改（base=${base}），沒有開 reviewer。"
  exit 0
fi

# --- prompt：範本的 {{PROJECT_FOCUS}} 換成專案的 review 重點、{{LEVEL}} 換成等級，再接上輸出格式 ---
focus_text="$run_dir/round-$round.focus.tmp"
if [ -s "$run_dir/focus.md" ]; then cp "$run_dir/focus.md" "$focus_text"; else echo "（專案沒有設定，照下面的通用重點）" > "$focus_text"; fi
{
  awk -v f="$focus_text" -v level="$level" '
    $0 == "{{PROJECT_FOCUS}}" { while ((getline l < f) > 0) print l; next }
    { gsub(/\{\{LEVEL\}\}/, level); print }' "$SKILL_DIR/$template"
  echo
  cat "$SKILL_DIR/output-format.md"
  echo
  echo "## 這一輪"
  echo
  echo "- 輪次：第 $round 輪"
  echo "- diff：\`$diff_file\`（\`git diff $base\` 到工作目錄，含未 commit 的修改與未追蹤的檔案$( [ ${#paths[@]} -gt 0 ] && printf '；只含 %s' "${paths[*]}" )）"
  echo "- repo 根目錄：\`${repo_root}\`（--path 與 diff 裡的路徑都相對於這裡）"
  if [ ${#abs_read_dirs[@]} -gt 0 ]; then
    echo "- 另外可以讀的資料夾（例如被測的 app，對照實際行為用）："
    for d in "${abs_read_dirs[@]}"; do echo "  - \`$d\`"; done
  fi
  echo
  echo "## 前幾輪已處理的問題"
  echo
  if [ -s "$run_dir/ledger.json" ]; then
    echo "下列問題已經處理過。**不要重提**，除非你有新的證據（例如修正本身有錯、修正不完整、或引入了新問題），重提時在 summary 開頭寫「重提 <id>：」並說明新的證據。"
    echo
    jq -r '.[] | "- \(.id)（\(.decision)）`\(.file)` \(.summary)" + (if .decision == "fix" then "　→ 已修正：\(.fix // "")" else "　→ \(.reason // "")" end)' "$run_dir/ledger.json"
  else
    echo "（第一輪，沒有）"
  fi
} > "$prompt_file"
rm -f "$focus_text"

schema='{
  "type": "object",
  "required": ["findings"],
  "properties": {
    "findings": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["category", "file", "location", "severity", "summary", "failure_scenario"],
        "properties": {
          "category": {"type": "string", "enum": ["bug", "missing-coverage", "security", "rule", "maintainability"]},
          "file": {"type": "string"},
          "location": {"type": "string"},
          "severity": {"type": "string", "enum": ["high", "medium", "low"]},
          "summary": {"type": "string"},
          "failure_scenario": {"type": "string"},
          "suggestion": {"type": "string"}
        }
      }
    }
  }
}'

# --- reviewer ---
# 唯讀：只給讀檔、搜尋的工具（不給 Bash：git diff --output 之類的參數能寫檔），不載入 MCP；
# dontAsk 讓任何需要同意的操作直接被拒絕（會記在 permission_denials）。
# 另外用 --disallowedTools 明確禁止會執行指令、寫檔、連網的工具：使用者或專案設定的 allow 規則仍然有效，
# 而 deny 規則優先於 allow，也套用到 code-review 開的 subagent
deny_tools=(Bash Edit Write NotebookEdit WebFetch WebSearch)
case "$reviewer" in
  prompt)
    args=(--tools "Read,Grep,Glob") ;;
  code-review)
    # code-review skill 可能開 subagent；diff 已經在 run 目錄，不需要 git 指令
    args=(--tools "Read,Grep,Glob,Agent,Skill" --allowedTools "Skill" "Agent") ;;
esac

# 安全網：記下 reviewer 執行前的工作目錄狀態（追蹤檔案的修改、未追蹤檔案的內容），跑完比對
# 巢狀 repo（結尾是 /）略過；讀不到的檔案記成 unreadable。
# 每個 git 指令各自檢查：{ } 群組的結束碼只看最後一個指令，git status、git diff 失敗會被蓋過
worktree_state() {
  { git status --porcelain=v1 -z --untracked-files=all || return 1
    git diff --no-color --no-ext-diff --binary HEAD || return 1
    git ls-files -z --others --exclude-standard | while IFS= read -r -d '' f; do
      case "$f" in */) continue ;; esac
      shasum -- "$f" 2>/dev/null || echo "unreadable $f"
    done || return 1
  } | shasum | cut -d' ' -f1
}
state_before="$(worktree_state)" && [ -n "$state_before" ] || die "記不下 reviewer 執行前的工作目錄狀態（git status、git diff 或 git ls-files 失敗）"
args=(-p "${args[@]}" --disallowedTools "${deny_tools[@]}" --strict-mcp-config --permission-mode dontAsk
      --add-dir "$run_dir" --no-session-persistence
      --output-format stream-json --verbose --json-schema "$schema")
for d in ${abs_read_dirs[@]+"${abs_read_dirs[@]}"}; do args+=(--add-dir "$d"); done
[ -n "$model" ] && args+=(--model "$model")
[ -n "$budget" ] && args+=(--max-budget-usd "$budget")
[ -n "$setting_sources" ] && args+=(--setting-sources "$setting_sources")
claude "${args[@]}" < "$prompt_file" > "$stream_file" || die "reviewer 執行失敗，完整輸出：$stream_file"
state_after="$(worktree_state)" && [ -n "$state_after" ] || die "記不下 reviewer 執行後的工作目錄狀態（git status、git diff 或 git ls-files 失敗），無法確認 reviewer 沒有改到檔案"
[ "$state_after" = "$state_before" ] \
  || die "reviewer 執行期間工作目錄有變動（reviewer 應該是唯讀的）。先用 git status、git diff 檢查，不要把這些變動當成作者的修改。完整輸出：${stream_file}"
jq -c 'select(.type == "result")' "$stream_file" | tail -n 1 > "$raw_file"
if [ ! -s "$raw_file" ] || [ "$(jq -r '.is_error' "$raw_file")" = "true" ] || [ "$(jq -r '.structured_output | type' "$raw_file")" != "object" ]; then
  die "reviewer 沒有回傳結構化結果（subtype=$(jq -r '.subtype // "?"' "$raw_file" 2>/dev/null)），完整輸出：$stream_file"
fi
jq '.structured_output' "$raw_file" > "$review_file"
jq -r '(.permission_denials // [])[] | "\(.tool_name) \(.tool_input | (.file_path // .path // .command // .pattern // tostring))"' "$raw_file" > "$denied_file"
cost="$(jq -r '.total_cost_usd // "?"' "$raw_file")"

# code-review：skill 在 fork 裡執行，結果不會回到 reviewer（只回「Skill execution completed」），
# 所以從完整輸出取 Skill 那次呼叫底下（parent_tool_use_id 是它的 id）最後一次 StructuredOutput 當結果。
# 取不到就失敗：reviewer 依指示回傳的是空陣列，拿它當結果會變成假的「沒有問題」
if [ "$reviewer" = "code-review" ]; then
  skill_id="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Skill" and .input.skill == "code-review") | .id' "$stream_file" | tail -n 1)"
  [ -n "$skill_id" ] || die "reviewer 沒有執行 code-review skill，完整輸出：${stream_file}"
  fork_findings="$(jq -c --arg id "$skill_id" 'select(.type == "assistant" and .parent_tool_use_id == $id) | .message.content[]? | select(.type == "tool_use" and .name == "StructuredOutput") | .input | select(.findings | type == "array")' "$stream_file" | tail -n 1)"
  [ -n "$fork_findings" ] || die "取不到 code-review skill 的結果，完整輸出：${stream_file}"
  echo "$fork_findings" | jq '.' > "$review_file"
fi

echo "round ${round}：$(jq '.findings | length' "$review_file") 條問題，費用 \$$cost"
echo "結果：$review_file"
if [ -s "$denied_file" ]; then
  echo "⚠ review 不完整：reviewer 有 $(wc -l < "$denied_file" | tr -d ' ') 個操作被擋下（多半是讀不到範圍外的檔案；需要時用 --read-dir 加上）："
  sed 's/^/  - /' "$denied_file"
  echo "清單：$denied_file"
else
  rm -f "$denied_file"
fi
