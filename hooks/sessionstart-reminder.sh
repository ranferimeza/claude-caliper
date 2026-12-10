#!/usr/bin/env bash
set -o pipefail

# SessionStart hook: put a short reminder in front of the model at the start of
# a session (startup, /clear, compaction; not resume, which replays the saved
# one). Skill descriptions alone don't make the model reach for `design` or
# `pr-create` on a small, direct request: measured with skill-eval's
# trigger_check.py, it explores and writes the file instead. A line that is
# already in context on turn one weighs more than a description among dozens of
# skills, so this restates when they apply and why.
#
# Plain stdout is added to the model's context. Quiet outside a git work tree
# (nothing to branch or commit there) and when `session_reminder` is false.
# Never blocks: any failure exits 0 with no output.
#
# Setting lookup: `caliper-settings set` normally runs from a Bash tool call,
# where CLAUDE_PLUGIN_DATA is unset and the file lands under the plugin root;
# a hook may get CLAUDE_PLUGIN_DATA set. Look in both places and treat either
# "false" as off, so the switch works whichever side wrote it.

input="$(cat)"
cwd="$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)"
[[ -n "$cwd" && -d "$cwd" ]] || exit 0
git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0

ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
SETTINGS="$ROOT/bin/caliper-settings"
if [[ -x "$SETTINGS" ]]; then
  for v in "$(env CLAUDE_PLUGIN_ROOT="$ROOT" "$SETTINGS" get session_reminder 2>/dev/null)" \
           "$(env -u CLAUDE_PLUGIN_DATA CLAUDE_PLUGIN_ROOT="$ROOT" "$SETTINGS" get session_reminder 2>/dev/null)"; do
    [[ "$v" == "false" ]] && exit 0
  done
fi

cat <<'TEXT'
caliper is active. Before writing code or files for any change, however small, invoke the caliper:design skill: it settles the branch and the approval point before work starts. To commit, push or open a PR, invoke caliper:pr-create. Both exist to keep work off the default branch, which changes only through a reviewed PR.
TEXT
exit 0
