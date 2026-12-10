#!/usr/bin/env bash
set -euo pipefail

# trigger_check.py with a fake `claude`: parses the stream, counts hits against
# the expected skill, and treats "no skill" as correct for the control prompts.

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/skills/skill-eval/scripts/trigger_check.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0
check_eq() { if [[ "$2" == "$3" ]]; then echo "PASS: $1"; pass=$((pass + 1)); else echo "FAIL: $1 (expected=[$2] actual=[$3])"; fail=$((fail + 1)); fi; }

# Fake: Spanish "script" prompts pick caliper:design, "commit y push" picks nothing,
# everything else answers in plain text.
cat > "$TMP/claude" <<'FAKE'
#!/usr/bin/env bash
prompt="$2"
case "$prompt" in
  *"Crea un script"*) echo '{"type":"system","subtype":"init","skills":["caliper:design","caliper:pr-create","other"]}'; echo '{"type":"assistant","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","name":"Skill","input":{"skill":"caliper:design"}}]}}' ;;
  *"commit y push"*) echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"git status"}}]}}' ;;
  *) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"respuesta"}]}}' ;;
esac
FAKE
chmod +x "$TMP/claude"

out="$(CLAUDE_BIN="$TMP/claude" python3 "$SCRIPT" --runs 2 --only design-es-small --only pr-es --only none-utf)"
row() { grep "^$1 " <<<"$out" | awk '{print $3}'; }
check_eq "reports how many skills the session loaded" "skills reported loaded: 3 (matching this plugin's skill names: 2)" "$(grep '^skills reported loaded' <<<"$out")"
check_eq "shows the tools used when no skill was picked" 1 "$(grep -c 'tools used: Bash' <<<"$out")"
check_eq "design prompt: both runs picked design" "2/2" "$(row design-es-small)"
check_eq "pr prompt without a Skill call counts as a miss" "0/2" "$(row pr-es)"
check_eq "control prompt with no skill counts as correct" "2/2" "$(row none-utf)"
check_eq "--only skips the other prompts" 0 "$(grep -c '^ticket-key ' <<<"$out" || true)"

# --desc: the fake only picks design when the plugin it is pointed at carries the new wording.
cat > "$TMP/claude2" <<'FAKE'
#!/usr/bin/env bash
dir="$4"
if grep -q "NEWWORDING" "$dir/skills/design/SKILL.md"; then
  echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"caliper:design"}}]}}'
else
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"directo"}]}}'
fi
FAKE
chmod +x "$TMP/claude2"
base="$(CLAUDE_BIN="$TMP/claude2" python3 "$SCRIPT" --runs 2 --only design-es-small | grep '^design-es-small ' | awk '{print $3}')"
var="$(CLAUDE_BIN="$TMP/claude2" python3 "$SCRIPT" --runs 2 --only design-es-small --desc 'design=Use when NEWWORDING says "quotes" ok' | grep '^design-es-small ' | awk '{print $3}')"
check_eq "current wording: no skill picked" "0/2" "$base"
check_eq "--desc wording reaches the plugin copy" "2/2" "$var"
check_eq "--desc leaves the real SKILL.md alone" 0 "$(grep -c NEWWORDING "$REPO_ROOT/skills/design/SKILL.md" || true)"

echo ""
echo "Results: $pass passed, $fail failed"
test "$fail" -eq 0
