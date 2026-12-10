#!/usr/bin/env bash
set -o pipefail

# PreToolUse(Bash): deny a `git push` that would update the repo's default
# branch. Work reaches main through a reviewed PR (pr-create -> pr-review ->
# pr-merge); a direct push skips every gate the plugin exists to enforce. The
# plugin's own pushes are `git push -u origin HEAD` from a feature branch and
# branch deletes, none of which this touches. It only guards Claude's Bash
# tool: the user can still push by hand in a terminal, deliberately.
#
# Denied: a refspec whose destination is the default branch (`origin main`,
# `HEAD:main`, `+x:refs/heads/main`, `:main` = delete), a push with no refspec
# while the current branch is the default branch, and --all / --mirror (they
# carry the default branch along). --dry-run passes.
# "Default branch" = main, master, and whatever origin/HEAD points at.
#
# A footgun guard, not a permission boundary (**See:** README.md in this
# directory): it reads command text, so it acts only on a `git ... push` that
# starts a command (after ; && || | or a newline, heredoc bodies skipped) and
# whose destination is a literal. Variables, substitutions, globs and an
# unreadable repo pass through. Bash 3.2 compatible (macOS /bin/bash).

input="$(cat)"
# Runs on every Bash call: bail before spawning jq unless a push is plausible.
[[ "$input" == *push* ]] || exit 0
[[ "$(jq -r '.tool_name // empty' <<<"$input")" == "Bash" ]] || exit 0
cmd="$(jq -r '.tool_input.command // empty' <<<"$input")"
[[ "$cmd" == *push* ]] || exit 0
cwd="$(jq -r '.cwd // empty' <<<"$input")"

deny() {
  jq -nc --arg r "Refusing to push to the default branch ($1). Changes reach it through a pull request (pr-create -> pr-review -> pr-merge), not a direct push. Work on a feature branch (a ticket-key name like PROJ-123-slug, or a short descriptive one) and push that with 'git push -u origin HEAD'. If you are on the default branch, create the feature branch first. If this command only quotes a push in text (a commit message or PR body), rephrase that text." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

# Drop heredoc bodies (their lines are data, not commands, #294), then split
# into one candidate command per line.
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

# resolve_dir <base> <dir> — print an existing directory, relative to <base>.
resolve_dir() {
  local p="$2"
  [[ "$p" != *[\$\`\*\?\[]* && -n "$p" ]] || return 1
  case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
  [[ "$p" == /* ]] || { [[ -n "$1" ]] || return 1; p="$1/$p"; }
  [[ -d "$p" ]] || return 1
  (cd "$p" 2>/dev/null && pwd -P)
}

check_segment() {
  local seg="$1" dir="$cwd" w i n sub=""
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
  [[ "$sub" == push ]] || return 0

  local defaults="main master" cur="" d t dst remote="" dry=0 all=0 skip=0 have_ref=0 npos=0
  if [[ -n "$dir" ]]; then
    cur="$(git -C "$dir" symbolic-ref --short -q HEAD 2>/dev/null)" || cur=""
    d="$(git -C "$dir" symbolic-ref --short -q refs/remotes/origin/HEAD 2>/dev/null)" || d=""
    [[ -z "$d" ]] || defaults="$defaults ${d#*/}"
  fi
  is_default() { [[ " $defaults " == *" $1 "* ]]; }

  for (( i = i + 1; i < n; i++ )); do
    t="${words[i]//[\"\']/}"
    if (( skip )); then skip=0; continue; fi
    case "$t" in
      -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
      --all|--mirror) all=1 ;;
      -n|--dry-run) dry=1 ;;
      -[A-Za-z]*n*) [[ "$t" == --* ]] || dry=1 ;;
      -*) ;;
      *)
        npos=$((npos + 1))
        if (( npos == 1 )); then remote="$t"; continue; fi
        have_ref=1
        t="${t#+}"
        [[ "$t" != *[\$\`\*\?\[]* ]] || continue
        if [[ "$t" == *:* ]]; then dst="${t##*:}"; else dst="$t"; fi
        [[ -n "$dst" ]] || continue
        if [[ "$dst" == HEAD ]]; then dst="$cur"; fi
        dst="${dst#refs/heads/}"
        [[ -n "$dst" ]] || continue
        if is_default "$dst"; then (( dry )) || deny "$dst"; fi
        ;;
    esac
  done
  (( dry )) && return 0
  if (( all )); then deny "--all/--mirror pushes every branch, the default included"; fi
  if (( ! have_ref )) && [[ -n "$cur" ]] && is_default "$cur"; then deny "$cur"; fi
  return 0
}

while IFS= read -r seg; do
  seg="${seg#"${seg%%[![:space:]]*}"}"
  [[ -n "$seg" ]] || continue
  check_segment "$seg"
done < <(printf '%s\n' "$cmd" | strip_heredocs | sed -E 's/(&&|\|\||[;|&(){}`])/\
/g')

exit 0
