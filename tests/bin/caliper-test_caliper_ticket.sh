#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCRIPT="$REPO_ROOT/bin/caliper-ticket"

pass=0
fail=0

check_eq() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    echo "PASS: $desc"; pass=$((pass + 1))
  else
    echo "FAIL: $desc (expected=[$expected] actual=[$actual])"; fail=$((fail + 1))
  fi
}

check_exit() {
  local desc="$1" expected="$2"; shift 2
  local rc=0
  "$@" >/dev/null 2>&1 || rc=$?
  check_eq "$desc" "$expected" "$rc"
}

# keys, joined with commas for one-line comparison
keys() { "$SCRIPT" keys "$1" 2>/dev/null | paste -sd, - || true; }

echo "=== keys ==="
check_eq "bare key in prose" "PROSERV-10986" "$(keys 'ver PROSERV-10986 por favor')"
check_eq "browse URL" "PROSERV-10986" "$(keys 'https://x.atlassian.net/browse/PROSERV-10986')"
check_eq "URL key comes before bare keys, duplicates dropped" "PROSERV-10986,ABC-1,DEF-22" \
  "$(keys 'ABC-1 y https://x.atlassian.net/browse/PROSERV-10986 y ABC-1 y DEF-22')"
check_eq "selectedIssue board URL" "ABC-7" "$(keys 'https://x.atlassian.net/jira/software/projects/ABC/boards/1?selectedIssue=ABC-7')"
check_eq "adjacent keys separated by one space" "ABC-1,DEF-2" "$(keys 'ABC-1 DEF-2')"
check_eq "punctuation around key" "MY_PROJ-12" "$(keys '(MY_PROJ-12).')"
check_eq "lowercase is not a key" "" "$(keys 'proserv-1')"
check_eq "letters glued before the key" "" "$(keys 'fooPROSERV-1')"
check_eq "letters glued after the key" "" "$(keys 'PROSERV-1x')"
check_eq "single-letter project is not a key" "" "$(keys 'A-1')"
check_eq "stdin input" "ABC-3" "$(printf 'fix ABC-3\n' | "$SCRIPT" keys - | paste -sd, -)"
check_exit "no key exits 1" 1 "$SCRIPT" keys "sin key"
check_exit "keys without argument exits 2" 2 "$SCRIPT" keys

echo "=== branch ==="
check_eq "slug is sanitized" "PROSERV-10986-create-ecs-fargate-infra-vpc-alb-dummy" \
  "$("$SCRIPT" branch PROSERV-10986 'Create ECS Fargate infra: VPC + ALB (dummy!)')"
check_eq "empty slug leaves the bare key" "PROSERV-1" "$("$SCRIPT" branch PROSERV-1 '!!!')"
check_eq "slug capped at 40 chars" "PROSERV-1-$(printf 'a%.0s' {1..40})" \
  "$("$SCRIPT" branch PROSERV-1 "$(printf 'a%.0s' {1..80})")"
check_exit "invalid key exits 2" 2 "$SCRIPT" branch proserv-1 foo
check_exit "branch missing slug exits 2" 2 "$SCRIPT" branch PROSERV-1

echo "=== from-branch ==="
check_eq "key-first branch" "PROSERV-10986" "$("$SCRIPT" from-branch PROSERV-10986-x)"
check_eq "feature/ prefix" "PROSERV-10986" "$("$SCRIPT" from-branch feature/PROSERV-10986-x)"
check_eq "integrate/ prefix, no slug" "PROSERV-10986" "$("$SCRIPT" from-branch integrate/PROSERV-10986)"
check_exit "main has no key" 1 "$SCRIPT" from-branch main
check_exit "ordinary feature branch has no key" 1 "$SCRIPT" from-branch feat/ticket-skill

echo "=== from-branch defaults to the current branch ==="
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git init -q "$TMP/r"
git -C "$TMP/r" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$TMP/r" switch -q -c ABC-5-thing
check_eq "current branch" "ABC-5" "$(cd "$TMP/r" && "$SCRIPT" from-branch)"

echo "=== usage ==="
check_exit "no subcommand exits 2" 2 "$SCRIPT"
check_exit "unknown subcommand exits 2" 2 "$SCRIPT" nope

echo ""
echo "Results: $pass passed, $fail failed"
test "$fail" -eq 0
