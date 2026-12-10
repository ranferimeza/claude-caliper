#!/usr/bin/env bash
set -euo pipefail

# Tests for hooks/pretooluse-guard-terraform-apply.sh: apply/destroy (and a
# `terraform test` that would apply) get an "ask"; plan, validate, plan-only
# tests, quoted text and unrelated commands pass silently.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HOOK="$REPO_ROOT/hooks/pretooluse-guard-terraform-apply.sh"
NEEDLE="This needs your confirmation"
PASS=0
FAIL=0

RAW_TMP="$(mktemp -d)"
trap 'rm -rf "$RAW_TMP"' EXIT
TMP="$(cd "$RAW_TMP" && pwd -P)"

# Fixtures: terraform dirs with different test suites.
mkdir -p "$TMP/safe/tests" "$TMP/default_apply/tests" "$TMP/mixed/tests" "$TMP/none" "$TMP/json/tests" "$TMP/commented/tests"
cat > "$TMP/safe/tests/a.tftest.hcl" <<'HCL'
run "one" {
  command = plan
}
run "two" {
  command = plan
  assert {
    condition     = true
    error_message = "x"
  }
}
HCL
cat > "$TMP/default_apply/tests/a.tftest.hcl" <<'HCL'
run "creates_things" {
  assert {
    condition     = true
    error_message = "x"
  }
}
HCL
cat > "$TMP/mixed/tests/a.tftest.hcl" <<'HCL'
run "planned" {
  command = plan
}
run "applied" {
  command = apply
}
HCL
printf '{}\n' > "$TMP/json/tests/a.tftest.json"
cat > "$TMP/commented/tests/a.tftest.hcl" <<'HCL'
run "only_commented" {
  # command = plan
}
HCL

run_hook() {
  local cwd="$1" cmd="$2" out rc=0
  out="$(jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}' | AWS_PROFILE=acct-dev-1 "$HOOK" 2>&1)" || rc=$?
  printf '%s' "$out"
  [[ $rc -eq 0 ]] || printf ' EXIT:%s' "$rc"
}

assert_ask() {
  local desc="$1" cwd="$2" cmd="$3" out
  out="$(run_hook "$cwd" "$cmd")"
  if jq -e --arg n "$NEEDLE" '.hookSpecificOutput.permissionDecision == "ask" and (.hookSpecificOutput.permissionDecisionReason | contains($n))' <<<"$out" >/dev/null 2>&1; then
    echo "PASS: ask   $desc"; PASS=$((PASS + 1))
  else
    echo "FAIL: ask   $desc (output=[$out])"; FAIL=$((FAIL + 1))
  fi
}

assert_pass() {
  local desc="$1" cwd="$2" cmd="$3" out
  out="$(run_hook "$cwd" "$cmd")"
  if [[ -z "$out" ]]; then
    echo "PASS: pass  $desc"; PASS=$((PASS + 1))
  else
    echo "FAIL: pass  $desc (output=[$out])"; FAIL=$((FAIL + 1))
  fi
}

S="$TMP/safe"; D="$TMP/default_apply"; X="$TMP/mixed"; N="$TMP/none"

echo "=== ask: apply / destroy ==="
assert_ask "terraform apply"                     "$S" 'terraform apply'
assert_ask "apply -auto-approve"                 "$S" 'terraform apply -auto-approve'
assert_ask "apply a saved plan"                  "$S" 'terraform apply tfplan'
assert_ask "-chdir apply"                        "$S" 'terraform -chdir=infra apply'
assert_ask "destroy"                             "$S" 'terraform destroy'
assert_ask "tofu apply"                          "$S" 'tofu apply'
assert_ask "terragrunt run-all apply"            "$S" 'terragrunt run-all apply'
assert_ask "terragrunt apply-all"                "$S" 'terragrunt apply-all'
assert_ask "terragrunt run --all destroy"        "$S" 'terragrunt run --all destroy'
assert_ask "full path binary"                    "$S" '/usr/local/bin/terraform apply'
assert_ask "after cd"                            "$S" 'cd terraform && terraform apply'
assert_ask "env prefix"                          "$S" 'AWS_PROFILE=prod terraform apply'
assert_ask "inside an if"                        "$S" 'if true; then terraform destroy; fi'
assert_ask "piped yes"                           "$S" 'yes | terraform apply'
assert_ask "quoted word"                         "$S" 'terraform "apply"'

echo "=== ask: terraform test that would apply ==="
assert_ask "run block without command"           "$D" 'terraform test'
assert_ask "mixed plan and apply"                "$X" 'terraform test'
assert_ask "-chdir into an unsafe suite"         "$S" "terraform -chdir=$D test"
assert_ask "tftest.json is unreadable here"      "$TMP/json" 'terraform test'
assert_ask "commented 'command = plan' doesn't count" "$TMP/commented" 'terraform test'
assert_ask "tofu test"                           "$D" 'tofu test'

echo "=== pass ==="
assert_pass "plan"                               "$S" 'terraform plan'
assert_pass "plan -out"                          "$S" 'terraform plan -out=tfplan'
assert_pass "validate"                           "$S" 'terraform validate'
assert_pass "fmt"                                "$S" 'terraform fmt -check -recursive'
assert_pass "init"                               "$S" 'terraform init -backend=false'
assert_pass "show / output / state list"         "$S" 'terraform show tfplan; terraform output; terraform state list'
assert_pass "test with plan-only runs"           "$S" 'terraform test'
assert_pass "test, no test files"                "$N" 'terraform test'
assert_pass "-chdir into a plan-only suite"      "$D" "terraform -chdir=$S test"
assert_pass "validate chained with a safe test"  "$S" 'terraform validate && terraform test'
assert_pass "commit message mentioning apply"    "$S" 'git commit -m "docs: how to terraform apply"'
assert_pass "echo of an apply"                   "$S" 'echo terraform apply'
assert_pass "grep for apply"                     "$S" 'grep -rn apply terraform/'
assert_pass "heredoc body with apply"            "$S" $'cat <<\'EOF\'\nterraform apply\nEOF'
assert_pass "unrelated command"                  "$S" 'ls -la'
assert_pass "non-terraform apply"                "$S" 'kubectl apply -f x.yaml'

echo "=== reason shows the account ==="
out="$(run_hook "$S" 'terraform apply')"
if jq -e '.hookSpecificOutput.permissionDecisionReason | contains("acct-dev-1")' <<<"$out" >/dev/null 2>&1; then
  echo "PASS: reason names AWS_PROFILE"; PASS=$((PASS + 1))
else
  echo "FAIL: reason names AWS_PROFILE (output=[$out])"; FAIL=$((FAIL + 1))
fi

echo "=== non-Bash tool ignored ==="
out="$(jq -n '{tool_name:"Write",tool_input:{command:"terraform apply"},cwd:"/tmp"}' | "$HOOK" 2>&1 || true)"
if [[ -z "$out" ]]; then echo "PASS: non-Bash tool"; PASS=$((PASS + 1)); else echo "FAIL: non-Bash tool ($out)"; FAIL=$((FAIL + 1)); fi

echo ""
echo "=== Results: $PASS passed, $FAIL failed ==="
test "$FAIL" -eq 0
