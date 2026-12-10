#!/usr/bin/env bash
set -o pipefail

# PreToolUse(Bash): ask the user before Claude runs something that changes real
# infrastructure: `terraform|tofu|terragrunt apply` / `destroy` (also run-all,
# apply-all, -chdir=, a saved plan), and `terraform test` when a *.tftest.hcl
# under the directory has a run block that isn't `command = plan`: Terraform
# runs those as `apply` by default, creating real resources and destroying them
# afterwards. plan, validate, fmt, init and plan-only tests pass untouched.
#
# "ask", not "deny": an apply the user requested must stay possible, but it has
# to be a conscious click, not a model's inference. A hook's "ask" goes to the
# user's prompt even in auto mode (the classifier doesn't decide it). The prompt
# shows the command, directory and AWS_PROFILE, since engineers often hold
# several accounts (dev/QA/prod) at once.
#
# A footgun guard, not a permission boundary (**See:** README.md in this
# directory): it reads command text, so it acts only on a terraform/tofu/
# terragrunt command that starts a command (after ; && || | or a newline,
# heredoc bodies skipped). Variables, substitutions and wrappers pass. Any
# word equal to apply/destroy counts, so an odd false ask beats a missed apply.
# Bash 3.2 compatible (macOS /bin/bash).

input="$(cat)"
# Runs on every Bash call: bail before spawning jq unless it's plausible.
[[ "$input" == *terraform* || "$input" == *tofu* || "$input" == *terragrunt* ]] || exit 0
[[ "$(jq -r '.tool_name // empty' <<<"$input")" == "Bash" ]] || exit 0
cmd="$(jq -r '.tool_input.command // empty' <<<"$input")"
cwd="$(jq -r '.cwd // empty' <<<"$input")"

ask() {
  jq -nc --arg r "This needs your confirmation: $1. Command: ${cmd:0:300} | directory: ${2:-$cwd} | AWS_PROFILE: ${AWS_PROFILE:-unset (default credentials)}. Approve only if you asked Claude to do this in this conversation; otherwise deny, and Claude can use plan/validate/test (plan-only) instead." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "ask",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

strip_heredocs() {
  awk -v q="'" '
    BEGIN {
      re = "<<-?[ \t]*[\"" q "]?[A-Za-z_][A-Za-z0-9_]*[\"" q "]?"
      lead = "^<<-?[ \t]*[\"" q "]?"
      trail = "[\"" q "]?$"
    }
    skip != "" { l = $0; if (tab) sub(/^[ \t]+/, "", l); if (l == skip) skip = ""; next }
    {
      print
      if (match($0, re) && !(RSTART > 1 && substr($0, RSTART - 1, 1) == "<")) {
        d = substr($0, RSTART, RLENGTH); tab = (d ~ /^<<-/)
        sub(lead, "", d); sub(trail, "", d); skip = d
      }
    }'
}

KW_RE='^(then|do|else|time|exec|command|nohup|sudo|!)[[:space:]]+'
ENV_RE='^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+'

# tests_unsafe <dir>: succeed if a *.tftest.hcl under <dir> has more run blocks
# than `command = plan` lines, or any *.tftest.json exists (unreadable here).
tests_unsafe() {
  local dir="$1" f runs plans
  [[ -d "$dir" ]] || return 1
  if [[ -n "$(find "$dir" -maxdepth 4 -name .terraform -prune -o -name '*.tftest.json' -print 2>/dev/null | head -n 1)" ]]; then
    return 0
  fi
  while IFS= read -r f; do
    runs="$(grep -Ec '^[[:space:]]*run[[:space:]]+"' "$f" 2>/dev/null)" || runs=0
    plans="$(grep -Ec '^[[:space:]]*command[[:space:]]*=[[:space:]]*plan([[:space:]]|$)' "$f" 2>/dev/null)" || plans=0
    (( runs > plans )) && return 0
  done < <(find "$dir" -maxdepth 4 -name .terraform -prune -o -name '*.tftest.hcl' -print 2>/dev/null)
  return 1
}

check_segment() {
  local seg="$1" w i n bin dir="$cwd" is_test=0
  while [[ "$seg" =~ $KW_RE || "$seg" =~ $ENV_RE ]]; do seg="${seg#"${BASH_REMATCH[0]}"}"; done
  # shellcheck disable=SC2206  # word splitting is the point
  local words=($seg)
  bin="${words[0]:-}"; bin="${bin##*/}"
  case "$bin" in terraform|tofu|terragrunt) ;; *) return 0 ;; esac
  n=${#words[@]}
  for (( i = 1; i < n; i++ )); do
    w="${words[i]//[\"\']/}"
    case "$w" in
      apply|destroy|apply-all|destroy-all) ask "$bin $w changes real infrastructure" "$dir" ;;
      test) is_test=1 ;;
      -chdir=*)
        dir="${w#-chdir=}"
        [[ "$dir" == /* ]] || dir="${cwd:+$cwd/}$dir" ;;
    esac
  done
  if (( is_test )) && [[ "$bin" != terragrunt ]] && tests_unsafe "$dir"; then
    ask "$bin test has run blocks that aren't 'command = plan'; Terraform applies those by default (real resources, destroyed afterwards)" "$dir"
  fi
  return 0
}

while IFS= read -r seg; do
  seg="${seg#"${seg%%[![:space:]]*}"}"
  [[ -n "$seg" ]] || continue
  check_segment "$seg"
done < <(printf '%s\n' "$cmd" | strip_heredocs | sed -E 's/(&&|\|\||[;|&(){}`])/\
/g')

exit 0
