#!/usr/bin/env bash
set -o pipefail

# PreToolUse(Bash): deny a `git commit` made while the current branch is the
# repo's default branch. The push guard already keeps work off the remote's
# default branch; this keeps it off the local one too, so a commit on main
# never has to be unwound (or later pushed by hand) and every change starts on
# a feature branch that reaches main through a PR. The plugin's own commits
# (pr-create Step 5, implement) happen after it has created that branch. It
# only guards Claude's Bash tool: the user can still commit by hand.
#
# Denied: `git commit` (not --dry-run) while HEAD names main, master or what
# origin/HEAD points at, a branch with no commits yet included. A checkout or
# switch earlier in the same command line passes the later commit: the branch
# it lands on isn't known yet, and `git switch -c x && git commit` is the way
# to do this right. Only `git commit` is covered, not merge, cherry-pick or pull.
#
# A footgun guard, not a permission boundary (**See:** README.md in this
# directory): it reads command text and acts only on a `git ... commit` that
# starts a command (after ; && || | or a newline, heredoc bodies skipped).
# Variables, substitutions and an unreadable repo pass. Bash 3.2 compatible.

input="$(cat)"
# Runs on every Bash call: bail before spawning jq unless a commit is plausible.
[[ "$input" == *commit* ]] || exit 0
[[ "$(jq -r '.tool_name // empty' <<<"$input")" == "Bash" ]] || exit 0
cmd="$(jq -r '.tool_input.command // empty' <<<"$input")"
[[ "$cmd" == *commit* ]] || exit 0
cwd="$(jq -r '.cwd // empty' <<<"$input")"

deny() {
  jq -nc --arg r "Refusing to commit on the default branch ($1). Work starts on a feature branch and reaches it through a pull request. Create the branch first: a ticket-key name (caliper-ticket branch <KEY> <slug>) when the work comes from a ticket, otherwise propose a short descriptive name and get the user to confirm it, then 'git switch -c <branch>' (or /pr-create, which does this for uncommitted work). If this command only quotes a commit in text (a message or PR body), rephrase that text." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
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

resolve_dir() {
  local p="$2"
  [[ "$p" != *[\$\`\*\?\[]* && -n "$p" ]] || return 1
  case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
  [[ "$p" == /* ]] || { [[ -n "$1" ]] || return 1; p="$1/$p"; }
  [[ -d "$p" ]] || return 1
  (cd "$p" 2>/dev/null && pwd -P)
}

switched=0

check_segment() {
  local seg="$1" dir="$cwd" w i n sub="" cur="" d t dry=0 defaults="main master"
  while [[ "$seg" =~ $KW_RE || "$seg" =~ $ENV_RE ]]; do seg="${seg#"${BASH_REMATCH[0]}"}"; done
  # shellcheck disable=SC2206  # word splitting is the point
  local words=($seg)
  [[ "${words[0]:-}" == git ]] || return 0
  n=${#words[@]}; i=1
  while (( i < n )); do
    w="${words[i]//[\"\']/}"
    case "$w" in
      -C) i=$((i + 1)); dir="$(resolve_dir "$dir" "${words[i]//[\"\']/}")" || dir="" ;;
      -c|--git-dir|--work-tree|--namespace) i=$((i + 1)) ;;
      -*) ;;
      *) sub="$w"; break ;;
    esac
    i=$((i + 1))
  done
  case "$sub" in
    checkout|switch) switched=1; return 0 ;;
    commit) ;;
    *) return 0 ;;
  esac
  (( switched )) && return 0
  [[ -n "$dir" ]] || return 0
  for (( i = i + 1; i < n; i++ )); do
    t="${words[i]//[\"\']/}"
    [[ "$t" == --dry-run ]] && dry=1
  done
  (( dry )) && return 0
  cur="$(git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null)" || return 0
  [[ -n "$cur" ]] || return 0
  d="$(git -C "$dir" symbolic-ref --short -q refs/remotes/origin/HEAD 2>/dev/null)" || d=""
  [[ -z "$d" ]] || defaults="$defaults ${d#*/}"
  [[ " $defaults " == *" $cur "* ]] && deny "$cur"
  return 0
}

while IFS= read -r seg; do
  seg="${seg#"${seg%%[![:space:]]*}"}"
  [[ -n "$seg" ]] || continue
  check_segment "$seg"
done < <(printf '%s\n' "$cmd" | strip_heredocs | sed -E 's/(&&|\|\||[;|&(){}`])/\
/g')

exit 0
