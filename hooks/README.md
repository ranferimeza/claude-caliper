# Hooks

Hook scripts and configuration for the claude-caliper plugin.

## Files

| File | Purpose |
|------|---------|
| `hooks.json` | Hook registry — wired automatically by the plugin system |
| `pretooluse-deny-plan-md.sh` | PreToolUse(Edit/Write/MultiEdit): denies hand-edits to a rendered `plan.md`, pointing Claude at the `validate-plan` command that mutates `plan.json` instead |
| `pretooluse-guard-worktree-remove.sh` | PreToolUse(Bash): denies `git worktree remove <path>` when the payload's `cwd` is `<path>` or inside it. Deleting the session's own cwd refuses every later tool call until a restart, and a `cd` chained into the same call moves only the shell, not the session (#317). The deny tells Claude to leave first (`ExitWorktree`, or a standalone `cd` call) and retry. It is a footgun guard, not a permission rule: it acts only on a literal target (quoted, `~`, or relative to the cwd, a chained `cd`/`pushd`, or `git -C`). Relative targets pass when the base is unknown: a directory change it can't parse, a relative `cd` stacked on an earlier one, or a `-C` not directly before `worktree` that resolves to an existing directory, and lets everything else through |
| `sessionstart-reminder.sh` | SessionStart (`startup`, `clear`, `compact`; not `resume`, which replays the saved one): adds a two-sentence reminder to the model's context: use `caliper:design` before writing code or files for any change, `caliper:pr-create` to commit, push or open a PR, because both keep work off the default branch. Skill descriptions alone don't make the model pick them on small, direct requests (measure with `skills/skill-eval/scripts/trigger_check.py`). Quiet outside a git work tree and when the `session_reminder` setting is false (`caliper-settings set session_reminder false`; checked in the plugin root and in `CLAUDE_PLUGIN_DATA`, since a hook and a Bash call may not see the same one). Never blocks |
| `pretooluse-guard-push-default.sh` | PreToolUse(Bash): denies a `git push` that would update the default branch (`main`, `master`, or whatever `origin/HEAD` names): a refspec whose destination is it (`origin main`, `HEAD:main`, `:main`), a push with no refspec while on it, and `--all`/`--mirror`. Work reaches the default branch through a PR, never a direct push. `--dry-run`, feature-branch pushes (what `pr-create` runs) and branch deletes pass. Like the worktree guard it is a footgun guard, not a permission boundary: it acts only on a `git … push` that starts a command with a literal destination (heredoc bodies skipped), and variables, substitutions and an unreadable repo pass. It has no bypass: it only covers Claude's Bash tool, so a deliberate push stays possible by hand in a terminal |
| `pretooluse-guard-commit-default.sh` | PreToolUse(Bash): denies a `git commit` while the current branch is the default branch (`main`, `master`, or whatever `origin/HEAD` names; a branch with no commits yet included), the local twin of the push guard: work starts on a feature branch (ticket-key name, or a short one the user confirmed) and reaches the default branch through a PR. `--dry-run` passes, and so does a `git switch`/`checkout` earlier in the same command (`git switch -c x && git commit`). Only `git commit` is covered, not merge, cherry-pick or pull. Same footgun-guard limits: command text only, variables and an unreadable repo pass, Claude's Bash tool only, no bypass: a deliberate commit stays possible by hand in a terminal |
| `pretooluse-guard-terraform-apply.sh` | PreToolUse(Bash): asks the user before `terraform`/`tofu`/`terragrunt` `apply` or `destroy` (including `run-all`, `-chdir=`, a saved plan), and before a `terraform test` when a `*.tftest.hcl` under the directory has a `run` block that isn't `command = plan` (Terraform applies those by default: real resources, destroyed afterwards). The prompt shows the command, directory and `AWS_PROFILE`. `ask`, not `deny`, so an apply the user requested stays possible but is a conscious click; a hook `ask` reaches the user's prompt even in auto mode (not documented for `bypassPermissions`). plan, validate, fmt, init and plan-only tests pass. Same footgun-guard limits as the push guard: command text only, variables and wrappers pass, Claude's Bash tool only |
| `permission-request-accept-edits.sh` | PermissionRequest(Edit/Write): auto-allows writes into a `.claude/claude-caliper/` plan dir of the cwd, the main checkout, or a worktree nested under either. Those are protected `.claude/` paths, which prompt even in acceptEdits, and only a PermissionRequest allow gets past that. The target is checked with symlinks resolved; a path containing `..`, a symlink that doesn't resolve to an existing directory, `reviews.json` (it holds the review gates), or anything outside those dirs falls through to the normal prompt (#307). It never changes the permission mode. (The filename predates the removal of the design-approval acceptEdits switch.) All fallthrough paths emit `{"continue": true}` to avoid [anthropics/claude-code#12070](https://github.com/anthropics/claude-code/issues/12070) (silent fallthrough = deny). |
| `subagentstop-sync-agent-memory.sh` | SubagentStop: syncs a worktree subagent's `memory: project` writes back to the main repo's `.claude/agent-memory/` |

## Architecture

- **PreToolUse** — fires on every tool call. Used only for **deny** decisions (with `permissionDecisionReason` visible to Claude for self-correction). Never returns allow.
- **PermissionRequest** — fires only when a permission prompt would appear (or a call that can't prompt would be auto-denied), so auto-mode classifier approvals never reach it. Used only for Edit/Write, to auto-allow writes into the session's own plan dirs.

## Bash permissions are not caliper's job

caliper ships no Bash allow- or deny-list. Both used to exist and both were retired: a deny hook that scanned command text false-denied heredoc data lines (#294), and an allow hook that parsed commands against a safe-command list could be bypassed by trivial wrapping — `if true; then <cmd>; fi`, `X=$HOME <cmd>`, `true & <cmd>`, backticks — so it could auto-approve arbitrary code (#302). A bash parser written in bash can't be made a security boundary. (`pretooluse-guard-worktree-remove.sh` and `pretooluse-guard-push-default.sh` read command text too, but only to catch one self-inflicted mistake each: the first a wedged session, the second a direct push to the default branch (`pretooluse-guard-commit-default.sh` and `pretooluse-guard-terraform-apply.sh` likewise: a commit on the default branch, an unrequested apply). The worktree guard's reasoning follows. Missing a wrapped form costs nothing, and it denies only a target that resolves to the session's own cwd or a parent of it. It doesn't tell code from quoted text, so quoting a removal of the cwd's real path or of `.` in any text also gets denied: a heredoc, `-m`, or a `--body`. The deny says to rephrase in that case. Placeholders like `<WORKTREE_PATH>` and `$VARS` pass.)

Use Claude Code's own mechanisms instead — they parse commands with a real shell parser:

- **Auto mode** (`permissions.defaultMode: "auto"`) — the classifier approves routine commands, including in background subagents. Recommended for the large tier: background subagents (orchestrate's task implementers, the plan drafter) can't answer a prompt, so in default mode any call that would prompt is denied. A rule can cover the plan drafter's `caliper-draft` call (below), which moves its draft into `.claude/claude-caliper/`, but its Writes to `.caliper-draft/` pass only if the user has put the session in acceptEdits (subagents inherit the session's permission mode). Rules can't cover task implementers, which run whatever commands their task's tests need.
- **Native allow rules** to cut prompts in default-mode sessions. Rules covering caliper's own tooling:

  ```json
  {
    "permissions": {
      "allow": [
        "Bash(validate-plan:*)", "Bash(validate-design:*)", "Bash(caliper-settings:*)", "Bash(caliper-main-root:*)",
        "Bash(seed-agent-memory:*)", "Bash(sync-agent-memory:*)", "Bash(clear-worktree-scratch:*)", "Bash(caliper-phase-dispatch:*)",
        "Bash(caliper-draft:*)", "Bash(caliper-ticket:*)", "Bash(caliper-worktree-add:*)", "Bash(caliper-bootstrap-remote:*)", "Bash(jq:*)",
        "Glob", "Grep", "Skill"
      ]
    }
  }
  ```

  Avoid rules for commands that run code from their arguments (`python -c`, `node -e`, `npx`, `env`, `xargs`, `find -exec`, `awk` `system()`, `git -c core.fsmonitor=…`, `gh alias set --shell`, `gh extension`): in auto mode an allow rule also bypasses the classifier. That rules out blanket `Bash(git:*)` and `Bash(gh:*)`; allow specific subcommands instead (`Bash(git status:*)`).

The retired hook also read `~/.claude/safe-commands.txt` (or `$CLAUDE_SAFE_COMMANDS_FILE`) and allowed Read, Glob, Grep, Skill, WebFetch, WebSearch and ToolSearch for any path or domain. Neither applies any more: move entries you still want into `permissions.allow`, leaving out exec-capable ones and any-path `Read` / any-domain `WebFetch`.

## Coexistence with Personal Hooks

Multiple hooks of the same event type run independently. If you have personal hooks for domain-specific tools, they coexist without conflict.
