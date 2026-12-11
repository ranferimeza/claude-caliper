#!/usr/bin/env bash
set -euo pipefail

# ticket write-back wiring: the ticket_writeback setting, the supporting file
# the ticket skill points at, and the two call sites. Behavior against a live
# Jira site is not testable here.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

check() { if [[ "$2" == "$3" ]]; then echo "PASS: $1"; PASS=$((PASS + 1)); else echo "FAIL: $1 (expected=[$2] actual=[$3])"; FAIL=$((FAIL + 1)); fi; }
has() { grep -q -- "$2" "$3" && echo yes || echo no; }

settings() { env CLAUDE_PLUGIN_ROOT="$REPO_ROOT" CLAUDE_PLUGIN_DATA="$TMP" "$REPO_ROOT/bin/caliper-settings" "$@"; }

check "default is confirm"                 confirm "$(settings get ticket_writeback)"
settings set ticket_writeback off >/dev/null
check "can be set to off"                  off "$(settings get ticket_writeback)"
settings set ticket_writeback auto >/dev/null
check "can be set to auto"                 auto "$(settings get ticket_writeback)"
check "rejects a value outside the enum"   rejected "$(settings set ticket_writeback always >/dev/null 2>&1 && echo accepted || echo rejected)"
check "listed in the settings table"       yes "$(has x '`ticket_writeback`' "$REPO_ROOT/skills/caliper-settings/SKILL.md")"

WB="$REPO_ROOT/skills/ticket/writeback.md"
check "writeback.md exists"                yes "$([[ -f "$WB" ]] && echo yes || echo no)"
check "ticket skill points at it"          yes "$(has x 'writeback.md' "$REPO_ROOT/skills/ticket/SKILL.md")"
check "design calls write-back on start"   yes "$(has x 'event `start`' "$REPO_ROOT/skills/design/SKILL.md")"
check "pr-create calls it on pr-open"      yes "$(has x 'event `pr-open`' "$REPO_ROOT/skills/pr-create/SKILL.md")"
check "reads the setting"                  yes "$(has x 'ticket_writeback' "$WB")"
check "no plugin-root variable in a supporting file" no "$(has x 'CLAUDE_PLUGIN_ROOT' "$WB")"
check "never uses a delete operation"      no "$(grep -qi 'deleteJira' "$WB" && echo yes || echo no)"

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
test "$FAIL" -eq 0
