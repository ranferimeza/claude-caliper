#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/bin/caliper-worktree-add"

pass=0
fail=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Isolate from the host's git config; identity comes from the environment so a
# test can also run without one.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
ident() { export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com; }
no_ident() { unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL; }

check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $desc"; pass=$((pass + 1))
  else
    echo "FAIL: $desc (expected=[$expected] actual=[$actual])"; fail=$((fail + 1))
  fi
}

# run <repo> <args...>: the script runs from the main checkout, like the skills do.
run() { local r="$1"; shift; (cd "$r" && "$SCRIPT" "$@" 2>"$TMP/err" >/dev/null); }
rc_of() { local rc=0; "$@" || rc=$?; echo "$rc"; }
has_head() { git -C "$1" rev-parse --verify --quiet HEAD >/dev/null && echo yes || echo no; }

ident

echo "=== unborn repo ==="
git init -q -b main "$TMP/a"
check_eq "plain worktree add fails here (the bug)" fail \
  "$(git -C "$TMP/a" worktree add -q "$TMP/a/w0" -b x0 >/dev/null 2>&1 && echo ok || echo fail)"
run "$TMP/a" "$TMP/a/wt" PROSERV-1-thing
check_eq "worktree is on the feature branch" PROSERV-1-thing "$(git -C "$TMP/a/wt" branch --show-current)"
check_eq "base commit exists on the feature branch" 1 "$(git -C "$TMP/a/wt" rev-list --count HEAD)"
check_eq "the base commit is empty" 4b825dc642cb "$(git -C "$TMP/a/wt" rev-parse --short=12 'HEAD^{tree}')"
check_eq "main still has no commit" no "$(has_head "$TMP/a")"
check_eq "main branch ref was not created" no "$(git -C "$TMP/a" show-ref --verify --quiet refs/heads/main && echo yes || echo no)"
check_eq "tells the user on stderr" yes "$(grep -q 'empty base commit' "$TMP/err" && echo yes || echo no)"

echo "=== leaves the user's files alone ==="
git init -q -b main "$TMP/c"
echo staged > "$TMP/c/s.txt"; git -C "$TMP/c" add s.txt
echo loose > "$TMP/c/u.txt"
run "$TMP/c" "$TMP/c/wt" feat-c
check_eq "staged file still staged" "A  s.txt" "$(git -C "$TMP/c" status --short s.txt)"
check_eq "untracked file still untracked" "?? u.txt" "$(git -C "$TMP/c" status --short u.txt)"

echo "=== repo with commits: plain behaviour ==="
git init -q -b main "$TMP/d"
git -C "$TMP/d" commit -q --allow-empty -m real
base="$(git -C "$TMP/d" rev-parse HEAD)"
run "$TMP/d" "$TMP/d/wt" feat-d
check_eq "branches from HEAD" "$base" "$(git -C "$TMP/d/wt" rev-parse HEAD)"
check_eq "no extra commit made" 1 "$(git -C "$TMP/d" rev-list --count main)"
check_eq "silent" "" "$(cat "$TMP/err")"

echo "=== refuses the default branch ==="
git init -q -b main "$TMP/e"
check_eq "main refused: exit 2" 2 "$(rc_of run "$TMP/e" "$TMP/e/w1" main)"
check_eq "master refused: exit 2" 2 "$(rc_of run "$TMP/e" "$TMP/e/w2" master)"
git init -q -b trunk "$TMP/f"
check_eq "the branch HEAD names is refused" 2 "$(rc_of run "$TMP/f" "$TMP/f/w" trunk)"
check_eq "refusal creates nothing" no "$(has_head "$TMP/f")"
check_eq "invalid name: exit 2" 2 "$(rc_of run "$TMP/e" "$TMP/e/w3" 'bad name~')"
check_eq "wrong arg count: exit 2" 2 "$(rc_of run "$TMP/e" only-one)"

echo "=== failures leave the repo untouched ==="
git init -q -b main "$TMP/g"
git -C "$TMP/g" config user.useConfigOnly true
no_ident
check_eq "no identity: exits 1" 1 "$(rc_of run "$TMP/g" "$TMP/g/wt" feat-g)"
check_eq "no identity: says how to fix it" yes "$(grep -q 'git config user.name' "$TMP/err" && echo yes || echo no)"
check_eq "no identity: no branch created" no "$(git -C "$TMP/g" show-ref --verify --quiet refs/heads/feat-g && echo yes || echo no)"
ident
git init -q -b main "$TMP/h"
run "$TMP/h" "$TMP/h/wt" feat-h
check_eq "existing branch in an unborn repo: exits 1" 1 "$(rc_of run "$TMP/h" "$TMP/h/wt2" feat-h)"

echo "=== worktrees stay out of git status ==="
git init -q -b main "$TMP/x"
git -C "$TMP/x" commit -q --allow-empty -m seed
run "$TMP/x" "$TMP/x/.claude/worktrees/feat-x" feat-x
check_eq "exclude has the worktrees line" 1 "$(grep -cxF '.claude/worktrees/' "$TMP/x/.git/info/exclude")"
check_eq "exclude has the plan-artifacts line" 1 "$(grep -cxF '.claude/claude-caliper/' "$TMP/x/.git/info/exclude")"
mkdir -p "$TMP/x/.claude/claude-caliper/2026-01-01-t"; echo d > "$TMP/x/.claude/claude-caliper/2026-01-01-t/design.md"
check_eq "git status ignores worktrees and plan artifacts" "" "$(git -C "$TMP/x" status --short)"
run "$TMP/x" "$TMP/x/.claude/worktrees/feat-y" feat-y
check_eq "second worktree doesn't duplicate the lines" 2 "$(grep -cE '^\.claude/(worktrees|claude-caliper)/$' "$TMP/x/.git/info/exclude")"
git init -q -b main "$TMP/y"
printf 'custom-line' > "$TMP/y/.git/info/exclude"
run "$TMP/y" "$TMP/y/.claude/worktrees/feat-z" feat-z
check_eq "existing exclude without trailing newline is kept intact" "custom-line" "$(sed -n 1p "$TMP/y/.git/info/exclude")"
check_eq "line added on its own row" ".claude/worktrees/" "$(sed -n 2p "$TMP/y/.git/info/exclude")"
check_eq "unborn repo too: git status clean of .claude" "" "$(git -C "$TMP/y" status --short)"

echo ""
echo "Results: $pass passed, $fail failed"
test "$fail" -eq 0
