#!/usr/bin/env bash
set -euo pipefail

# Tests for hooks/pretooluse-guard-commit-default.sh: a `git commit` while the
# current branch is the default branch is denied; commits on feature branches,
# dry runs, a branch switch earlier in the same command, quoted text and
# anything unresolvable pass.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/pretooluse-guard-commit-default.sh"
NEEDLE="Refusing to commit on the default branch"
PASS=0
FAIL=0

RAW_TMP="$(mktemp -d)"
trap 'rm -rf "$RAW_TMP"' EXIT
TMP="$(cd "$RAW_TMP" && pwd -P)"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

mkrepo() { git init -q -b "$2" "$1"; git -C "$1" commit -q --allow-empty -m init; }
mkrepo "$TMP/on_main" main
mkrepo "$TMP/on_master" master
mkrepo "$TMP/on_feat" main; git -C "$TMP/on_feat" switch -q -c PROSERV-1-x
mkrepo "$TMP/on_trunk" trunk
git -C "$TMP/on_trunk" update-ref refs/remotes/origin/trunk HEAD
git -C "$TMP/on_trunk" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
git init -q -b main "$TMP/unborn_main"                 # no commits yet
git init -q -b feat-u "$TMP/unborn_feat"
mkrepo "$TMP/detached" main; git -C "$TMP/detached" checkout -q --detach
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

M="$TMP/on_main"; F="$TMP/on_feat"; T="$TMP/on_trunk"; U="$TMP/unborn_main"

echo "=== denied ==="
assert_deny "commit on main"                       "$M" 'git commit -m x'
assert_deny "commit -am on main"                   "$M" 'git commit -am "fix"'
assert_deny "commit on master"                     "$TMP/on_master" 'git commit -m x'
assert_deny "first commit in an unborn main"       "$U" 'git commit -m "first"'
assert_deny "custom default branch (origin/HEAD)"  "$T" 'git commit -m x'
assert_deny "after add"                            "$M" 'git add -A && git commit -m x'
assert_deny "amend on main"                        "$M" 'git commit --amend --no-edit'
assert_deny "allow-empty on main"                  "$M" 'git commit --allow-empty -m x'
assert_deny "message from a heredoc"               "$M" $'git commit -m "$(cat <<\'EOF\'\nfeat: x\nEOF\n)"'
assert_deny "env prefix"                           "$M" 'GIT_AUTHOR_NAME=a git commit -m x'
assert_deny "git -C into a repo on main"           "$TMP/plain" "git -C $M commit -m x"
assert_deny "inside an if"                         "$M" 'if true; then git commit -m x; fi'
assert_deny "-c option before the subcommand"      "$M" 'git -c user.name=a commit -m x'
assert_deny "a switch AFTER the commit doesn't help" "$M" 'git commit -m x && git switch -c feat'

echo "=== allowed ==="
assert_allow "commit on a feature branch"          "$F" 'git commit -m x'
assert_allow "commit in an unborn feature branch"  "$TMP/unborn_feat" 'git commit -m x'
assert_allow "empty base commit on a new branch"   "$TMP/unborn_feat" 'git commit --allow-empty -m "chore: initial empty commit"'
assert_allow "dry run on main"                     "$M" 'git commit --dry-run'
assert_allow "switch -c then commit"               "$M" 'git switch -c PROSERV-2-y && git commit -m x'
assert_allow "checkout -b then commit"             "$M" 'git checkout -b feat && git add -A && git commit -m x'
assert_allow "detached HEAD"                       "$TMP/detached" 'git commit -m x'
assert_allow "feature branch in the trunk repo"    "$T" 'git -C '"$F"' commit -m x'
assert_allow "not a repo"                          "$TMP/plain" 'git commit -m x'
assert_allow "git status on main"                  "$M" 'git status'
assert_allow "commit mentioned in an echo"         "$M" 'echo git commit -m x'
assert_allow "commit in a grep"                    "$M" 'git log --grep="git commit"'
assert_allow "commit-tree plumbing"                "$M" 'git commit-tree abc123 -m x'
assert_allow "heredoc body with a commit line"     "$M" $'cat <<\'EOF\'\ngit commit -m x\nEOF'
assert_allow "non-git command"                     "$M" 'terraform fmt'

echo "=== non-Bash tool ignored ==="
out="$(jq -n --arg d "$M" '{tool_name:"Write",tool_input:{command:"git commit -m x"},cwd:$d}' | "$HOOK" 2>&1 || true)"
if [[ -z "$out" ]]; then echo "PASS: non-Bash tool"; PASS=$((PASS + 1)); else echo "FAIL: non-Bash tool ($out)"; FAIL=$((FAIL + 1)); fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
test "$FAIL" -eq 0
