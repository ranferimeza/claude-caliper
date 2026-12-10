#!/usr/bin/env bash
set -euo pipefail

# hooks/sessionstart-reminder.sh: prints the reminder inside a git work tree,
# stays quiet outside one and when session_reminder is false (whichever data
# dir the setting was written to), and never fails.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/sessionstart-reminder.sh"
PASS=0
FAIL=0
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

check() { if [[ "$2" == "$3" ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1 (expected=[$2] actual=[$3])"; FAIL=$((FAIL + 1)); fi; }

git init -q -b main "$TMP/repo"
mkdir "$TMP/plain"

# A plugin root of its own so the tests never touch the real data/ directory.
mkplugin() {
  mkdir -p "$1/bin" "$1/data"
  cp "$REPO_ROOT/bin/caliper-settings" "$1/bin/"
  cp "$REPO_ROOT/defaults.json" "$1/"
}
mkplugin "$TMP/p_default"
mkplugin "$TMP/p_off_root";  printf '{"session_reminder": false}\n' > "$TMP/p_off_root/data/settings.json"
mkplugin "$TMP/p_off_data";  mkdir "$TMP/dataenv"; printf '{"session_reminder": false}\n' > "$TMP/dataenv/settings.json"
mkplugin "$TMP/p_bad";       printf 'not json' > "$TMP/p_bad/data/settings.json"

run() { # <plugin root> <cwd> [extra env...]
  local root="$1" cwd="$2"; shift 2
  jq -n --arg d "$cwd" '{hook_event_name:"SessionStart",source:"startup",cwd:$d}' | env CLAUDE_PLUGIN_ROOT="$root" "$@" "$HOOK" 2>/dev/null
}
rc() { local r=0; "$@" >/dev/null || r=$?; echo "$r"; }

out="$(run "$TMP/p_default" "$TMP/repo")"
check "inside a repo: names caliper:design"       1 "$(grep -c 'caliper:design' <<<"$out")"
check "inside a repo: names caliper:pr-create"    1 "$(grep -c 'caliper:pr-create' <<<"$out")"
check "reminder stays short (under 80 words)"     yes "$([[ $(wc -w <<<"$out") -lt 80 ]] && echo yes || echo no)"
check "outside a git repo: silent"                "" "$(run "$TMP/p_default" "$TMP/plain")"
check "setting off in the plugin root: silent"    "" "$(run "$TMP/p_off_root" "$TMP/repo")"
check "setting off in CLAUDE_PLUGIN_DATA: silent" "" "$(run "$TMP/p_off_data" "$TMP/repo" CLAUDE_PLUGIN_DATA="$TMP/dataenv")"
check "invalid settings.json: still on"           1 "$(run "$TMP/p_bad" "$TMP/repo" | grep -c 'caliper:design')"
check "no cwd in the input: silent"               "" "$(echo '{}' | env CLAUDE_PLUGIN_ROOT="$TMP/p_default" "$HOOK" 2>/dev/null)"
check "malformed input: exits 0, silent"          "0:" "$(r=0; o="$(echo 'garbage' | env CLAUDE_PLUGIN_ROOT="$TMP/p_default" "$HOOK" 2>/dev/null)" || r=$?; echo "$r:$o")"
check "exit code 0 when printing"                 0 "$(rc run "$TMP/p_default" "$TMP/repo")"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
test "$FAIL" -eq 0
