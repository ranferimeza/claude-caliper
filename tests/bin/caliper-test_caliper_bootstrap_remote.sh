#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/bin/caliper-bootstrap-remote"
WT_ADD="$REPO_ROOT/bin/caliper-worktree-add"

pass=0
fail=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $desc"; pass=$((pass + 1))
  else
    echo "FAIL: $desc (expected=[$expected] actual=[$actual])"; fail=$((fail + 1))
  fi
}
rc_of() { local rc=0; "$@" || rc=$?; echo "$rc"; }

# run <dir>: the script runs inside the feature worktree, as pr-create does.
run() { (cd "$1" && "$SCRIPT" "${@:2}" 2>"$TMP/err" >/dev/null); }
remote_heads() { git -C "$1" for-each-ref --format='%(refname:short)' refs/heads | sort | tr '\n' ' '; }

# mk <name> <remote-initial-branch>: an unborn repo + feature worktree (caliper's own
# flow) and a bare remote whose HEAD names <remote-initial-branch>.
mk() {
  git init -q -b main "$TMP/$1"
  git init -q --bare -b "$2" "$TMP/$1.git"
  git -C "$TMP/$1" remote add origin "$TMP/$1.git"
  (cd "$TMP/$1" && "$WT_ADD" "$TMP/$1/wt" PROSERV-1-thing >/dev/null 2>&1)
}

echo "=== empty remote ==="
mk a main
check_eq "bootstraps: exit 0" 0 "$(rc_of run "$TMP/a/wt")"
check_eq "remote gets only main" "main " "$(remote_heads "$TMP/a.git")"
check_eq "main is the empty base commit" "$(git -C "$TMP/a/wt" rev-parse HEAD)" "$(git -C "$TMP/a.git" rev-parse main)"
check_eq "main has no files" "" "$(git -C "$TMP/a.git" ls-tree -r --name-only main)"
check_eq "origin/HEAD resolves" origin/main "$(git -C "$TMP/a/wt" symbolic-ref --short refs/remotes/origin/HEAD)"
check_eq "local main stays unborn" no "$(git -C "$TMP/a" rev-parse --verify --quiet main >/dev/null && echo yes || echo no)"
check_eq "second run: nothing to do (3)" 3 "$(rc_of run "$TMP/a/wt")"

echo "=== work then rebases cleanly (even a README) ==="
echo hi > "$TMP/a/wt/README.md"
git -C "$TMP/a/wt" add README.md
git -C "$TMP/a/wt" commit -q -m "feat: readme"
check_eq "rebase onto origin/main works" 0 "$(rc_of git -C "$TMP/a/wt" rebase -q origin/main)"
check_eq "PR range is only the work" 1 "$(git -C "$TMP/a/wt" rev-list --count origin/main..HEAD)"

echo "=== remote took the feature branch as default ==="
mk b PROSERV-1-thing
git -C "$TMP/b/wt" push -q origin PROSERV-1-thing
check_eq "bootstraps main beside it: exit 0" 0 "$(rc_of run "$TMP/b/wt")"
check_eq "remote has both" "PROSERV-1-thing main " "$(remote_heads "$TMP/b.git")"
check_eq "tells what to change for the default" yes "$(grep -q "default branch" "$TMP/err" && echo yes || echo no)"

echo "=== remote already has a base ==="
mk c main
git -C "$TMP/c" commit -q --allow-empty -m seed
git -C "$TMP/c" push -q origin main
check_eq "existing main: exit 3" 3 "$(rc_of run "$TMP/c/wt")"
mk d develop
git -C "$TMP/d" commit -q --allow-empty -m seed
git -C "$TMP/d" push -q origin main:develop
check_eq "any other branch counts as a base: exit 3" 3 "$(rc_of run "$TMP/d/wt")"
check_eq "nothing was pushed" "develop " "$(remote_heads "$TMP/d.git")"

echo "=== roots with files, default branch, no remote, unreachable ==="
git init -q -b main "$TMP/e"
git init -q --bare "$TMP/e.git"
git -C "$TMP/e" remote add origin "$TMP/e.git"
echo x > "$TMP/e/f"; git -C "$TMP/e" add f; git -C "$TMP/e" commit -q -m real
git -C "$TMP/e" checkout -q -b feat-e
check_eq "root commit with files: pushes a separate empty commit, exit 0" 0 "$(rc_of run "$TMP/e")"
check_eq "remote main has no files" "" "$(git -C "$TMP/e.git" ls-tree -r --name-only main)"
check_eq "main is a single empty commit" 1 "$(git -C "$TMP/e.git" rev-list --count main)"
check_eq "rebase onto it works despite the unrelated roots" 0 "$(rc_of git -C "$TMP/e" rebase -q origin/main)"
check_eq "PR range is the work only" 1 "$(git -C "$TMP/e" rev-list --count origin/main..HEAD)"
git -C "$TMP/e" checkout -q main
check_eq "on main: exit 2" 2 "$(rc_of run "$TMP/e")"
git init -q -b main "$TMP/f"
(cd "$TMP/f" && "$WT_ADD" "$TMP/f/wt" feat-f >/dev/null 2>&1)
check_eq "no remote: exit 2" 2 "$(rc_of run "$TMP/f/wt")"
check_eq "unreachable remote: exit 1" 1 "$(git -C "$TMP/f" remote add origin "$TMP/nope.git"; rc_of run "$TMP/f/wt")"

echo ""
echo "Results: $pass passed, $fail failed"
test "$fail" -eq 0
