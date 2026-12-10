#!/usr/bin/env bash
set -euo pipefail

# Tests for hooks/pretooluse-guard-push-default.sh: a `git push` that would
# update the default branch is denied; pushes of feature branches, dry runs,
# deletes of other branches, quoted text, and anything unresolvable pass.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/pretooluse-guard-push-default.sh"
NEEDLE="Refusing to push to the default branch"
PASS=0
FAIL=0

RAW_TMP="$(mktemp -d)"
trap 'rm -rf "$RAW_TMP"' EXIT
TMP="$(cd "$RAW_TMP" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# ON_MAIN sits on main; ON_FEAT on a feature branch; ON_TRUNK has origin/HEAD
# pointing at a non-standard default branch (trunk).
mkrepo() { git init -q -b "$2" "$1"; git -C "$1" commit -q --allow-empty -m init; }
mkrepo "$TMP/on_main" main
mkrepo "$TMP/on_feat" main; git -C "$TMP/on_feat" switch -q -c PROSERV-1-x
mkrepo "$TMP/on_trunk" trunk
git -C "$TMP/on_trunk" update-ref refs/remotes/origin/trunk HEAD
git -C "$TMP/on_trunk" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
git -C "$TMP/on_trunk" switch -q -c feat-t
mkdir "$TMP/plain"

run_hook() {
  local cwd="$1" cmd="$2" out rc=0
  out="$(jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | "$HOOK" 2>&1)" || rc=$?
  printf '%s' "$out"
  [[ $rc -eq 0 ]] || printf ' EXIT:%s' "$rc"
}

assert_deny() {
  local desc="$1" cwd="$2" cmd="$3" out
  out="$(run_hook "$cwd" "$cmd")"
  if jq -e --arg n "$NEEDLE" '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains($n))' <<<"$out" >/dev/null 2>&1; then
    echo "PASS: deny  $desc"; PASS=$((PASS + 1))
  else
    echo "FAIL: deny  $desc (output=[$out])"; FAIL=$((FAIL + 1))
  fi
}

assert_allow() {
  local desc="$1" cwd="$2" cmd="$3" out
  out="$(run_hook "$cwd" "$cmd")"
  if [[ -z "$out" ]]; then
    echo "PASS: allow $desc"; PASS=$((PASS + 1))
  else
    echo "FAIL: allow $desc (output=[$out])"; FAIL=$((FAIL + 1))
  fi
}

M="$TMP/on_main"; F="$TMP/on_feat"; T="$TMP/on_trunk"

echo "=== denied ==="
assert_deny "bare push on main"                        "$M" 'git push'
assert_deny "origin main"                              "$F" 'git push origin main'
assert_deny "origin master"                            "$F" 'git push origin master'
assert_deny "-u origin HEAD while on main"             "$M" 'git push -u origin HEAD'
assert_deny "HEAD:main from a feature branch"          "$F" 'git push origin HEAD:main'
assert_deny "force to refs/heads/main"                 "$F" 'git push --force origin +feat:refs/heads/main'
assert_deny "delete main"                              "$F" 'git push origin :main'
assert_deny "--delete main"                            "$F" 'git push origin --delete main'
assert_deny "--all"                                    "$F" 'git push --all origin'
assert_deny "--mirror"                                 "$F" 'git push --mirror'
assert_deny "quoted refspec"                           "$F" 'git push origin "HEAD:main"'
assert_deny "chained after commit"                     "$F" 'git add -A && git commit -m x && git push origin main'
assert_deny "after cd, in a subshell"                  "$F" '(cd /tmp; git push origin main)'
assert_deny "inside an if"                             "$F" 'if true; then git push origin main; fi'
assert_deny "env prefix"                               "$F" 'GIT_SSH_COMMAND=ssh git push origin main'
assert_deny "git -C into a repo on main (bare push)"   "$TMP/plain" "git -C $M push"
assert_deny "custom default branch (origin/HEAD)"      "$T" 'git push origin trunk'
assert_deny "custom default branch from the feature"   "$T" 'git push origin HEAD:trunk'
assert_deny "multiple refspecs, one is main"           "$F" 'git push origin feat main'

echo "=== allowed ==="
assert_allow "push feature branch (what pr-create runs)" "$F" 'git push -u origin HEAD'
assert_allow "force-with-lease from a feature branch"    "$F" 'git push -u origin HEAD --force-with-lease'
assert_allow "explicit feature name"                     "$M" 'git push origin PROSERV-1-x'
assert_allow "bare push on a feature branch"             "$F" 'git push'
assert_allow "dry run to main"                           "$F" 'git push --dry-run origin main'
assert_allow "-n dry run on main"                        "$M" 'git push -n'
assert_allow "delete a merged branch (delete-merged-branch)" "$F" 'git push --force-with-lease=refs/heads/old:abc123 origin --delete refs/heads/old'
assert_allow "the sanctioned bootstrap bin (its push is internal)" "$F" 'caliper-bootstrap-remote origin'
assert_allow "feature branch in the trunk repo"          "$T" 'git push -u origin HEAD'
assert_allow "a branch merely containing main"           "$F" 'git push origin maintenance'
assert_allow "tag push"                                  "$F" 'git push origin v1.2.3'
assert_allow "variable destination (unresolvable)"       "$F" 'git push origin "$BRANCH"'
assert_allow "substitution destination (unresolvable)"   "$F" 'git push origin $(git branch --show-current)'
assert_allow "not a repo: only explicit names matter"    "$TMP/plain" 'git push -u origin HEAD'
assert_allow "other git subcommand mentioning push"      "$M" 'git commit -m "docs: never git push origin main"'
assert_allow "echo of a push"                            "$M" 'echo git push origin main'
assert_allow "heredoc body quoting a push"               "$M" $'git commit -m "$(cat <<\'EOF\'\nfix: x\n\ngit push origin main\nEOF\n)"'
assert_allow "no push at all"                            "$M" 'git status'
assert_allow "gh pr merge is a server-side merge"        "$M" 'gh pr merge 12 --squash'

echo "=== not a Bash call ==="
out="$(jq -n --arg d "$M" '{tool_name:"Edit",tool_input:{command:"git push origin main"},cwd:$d}' | "$HOOK" 2>&1)" || true
if [[ -z "$out" ]]; then echo "PASS: allow non-Bash tool"; PASS=$((PASS + 1)); else echo "FAIL: non-Bash tool ($out)"; FAIL=$((FAIL + 1)); fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
[[ $FAIL -eq 0 ]]
