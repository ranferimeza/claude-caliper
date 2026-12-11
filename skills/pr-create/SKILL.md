---
name: pr-create
description: Use when work is complete and ready to create a PR for review. Triggers include "/pr-create", "create a PR", "commit and push", "open a PR".
---

# Create PR

Commit, push, and create PR — ready for external review.

**Core principle:** Never commit or push directly to main. All changes go through feature branches and PRs.

**Workflow stops at PR creation.** After bots and reviewers post feedback, use `/pr-review` to address it, then `/pr-merge` to merge and clean up.

## Workflow

### Step 1: Identify Changes

```bash
git status && git diff --stat && git log --oneline -5
```

A clean tree alone isn't a reason to stop: a fully committed, unpushed branch (orchestrate hands one over) still needs a push and a PR. Step 2 decides.

### Step 2: Detect Branch Context

```bash
git branch --show-current
git symbolic-ref --short refs/remotes/origin/HEAD
```

Line 1 is `CURRENT_BRANCH`; line 2 is `origin/<DEFAULT_BRANCH>`. If line 2 errors (the clone has no `origin/HEAD`), run `git remote set-head origin --auto` and repeat it. Plain calls, read and carried forward, because the worktree-isolation guard refuses tests on `$(git …)` results (**See:** `skills/design/worktree-isolation.md`).

Use `<DEFAULT_BRANCH>` (never hardcode `main`) for all subsequent steps. `<BASE>` is the `--base` branch when given, else `<DEFAULT_BRANCH>`.

**Empty remote** (no default branch to base on: both commands above fail and `git ls-remote --heads origin` lists nothing, or only this feature branch): run `caliper-bootstrap-remote` before pushing. It creates `main` as an empty commit (the branch's own empty root when `caliper-worktree-add` made one, else a fresh one), so nobody has to create anything in GitHub/GitLab, and the rebase in Step 6 has no conflicts. Exit 0 or 3 means a base exists: repeat the Step 2 commands (it already ran `set-head`) and continue normally. Exit 1 or 2 (no permission to create branches, no git identity, or not on a feature branch): push the feature branch (Step 7), report the script's message and stop, without retrying. Its `NOTE:` line (the remote kept the feature branch as default) goes into your summary verbatim. This script is the only way to create the default branch: never `git push` it yourself, not even to unblock this.

**Nothing to ship?** If Step 1 showed no uncommitted changes, fetch (a stale `origin/<BASE>` overcounts) and list the commits ahead of the base:

```bash
git fetch origin
git log --oneline origin/<BASE>..HEAD
```

Stop only if this is empty too: no uncommitted changes and no commits ahead of the base means there's nothing to push or open a PR for.

**If on default branch:**
1. Sync with origin first (fetch → rebase); with no commits yet (`git rev-parse --verify HEAD` fails) just fetch, since there is nothing to rebase and Step 6 rebases the new branch onto `origin/<BASE>`. Stash only if the tree is dirty, and restore that entry by its SHA: a `pop` after an empty stash takes another session's entry from the shared stack
2. If local main has unpushed commits, **warn user and list them** before any push
3. Create the feature branch before committing anything: the ticket-key name (`caliper-ticket branch`) when the work comes from a ticket, otherwise propose a short descriptive name and wait for the user to confirm it. `git checkout -b <branch>`. With no commits yet, base it on the remote instead of the empty local branch, or its root commit shares no history with `origin/<BASE>` and GitHub refuses the PR: `git checkout -b <branch> origin/<BASE>`

**If on feature branch:** Continue on current branch.

### Step 3: Review Documentation

Check if changes require updates to README.md, CLAUDE.md, or docs/. Make updates if needed, stage with code changes.

### Step 4: Run Tests

Auto-detect the project's test runner and run tests. If tests fail, stop and help fix. If no tests found, note and continue.

Skip with `--skip-tests` or `-T`. If neither flag was passed, check `caliper-settings get skip_tests` — if it returns `true`, skip tests.

### Step 5: Stage and Commit

Skip this step when the tree is clean (the work is already committed). Otherwise stage specific files (avoid `git add .` to prevent accidental secrets inclusion).

If the repo commits its agent memory (`git ls-files .claude/agent-memory` lists files), also stage new or changed files under `.claude/agent-memory/`. The notes and index lines this work's subagents wrote then reach main through the merge. Left uncommitted, they block the bare `git worktree remove` at cleanup.

**Show staged diff summary before committing.** Create conventional commit with HEREDOC:

```bash
git commit -m "$(cat <<'EOF'
<type>(<scope>): <subject>

<body - what and why>

Co-Authored-By: Claude <noreply@anthropic.com>
EOF
)"
```

### Step 6: Rebase on Target Base

Rebase onto `<BASE>` (from Step 2):

```bash
git fetch origin
git rebase origin/<BASE>
```

Use bare `git fetch origin` (no branch arg) so `refs/remotes/origin/<BASE>` actually advances. `git fetch origin <BASE>` only updates `FETCH_HEAD`, leaving the remote-tracking ref stale — `git rebase origin/<BASE>` then rebases onto an outdated tip.

If conflicts occur, resolve them and re-run tests before continuing. Then run `caliper-memory-index normalize origin/<BASE>`, even when the rebase was a no-op (orchestrate's Catch Up rebases first). A `merge=union` rebase keeps both sides of touching agent-memory index hunks, so a pointer the base reworded can come back doubled; normalize commits the index collapsed to one line per note, and does nothing in a repo that doesn't track its memory. Exit 127 means the plugin updated mid-session: stop and tell the user to restart Claude Code. Any other non-zero exit: report it and stop. If the rebase leaves nothing ahead (`git log --oneline origin/<BASE>..HEAD` is empty, e.g. the work already landed on the base), stop and report it: there's nothing to push.

### Step 7: Push

```bash
git push -u origin HEAD
```

HEAD is the feature branch here; never `git push origin <DEFAULT_BRANCH>` or `HEAD:<DEFAULT_BRANCH>`. If branch was rebased and already has remote, use `git push -u origin HEAD --force-with-lease`. Always use `origin HEAD` explicitly — worktrees lose upstream tracking after rebase, so bare `git push` fails.

### Step 8: Create PR

If `gh pr view` already shows an open PR for this branch, the push updated it: report its URL and skip creation. Otherwise add `--base <BASE>` only when `--base` was given — written in as a literal, since a shell test in the same call as a body that mentions git gets the whole call refused under isolation:

```bash
gh pr create --title "<commit subject>" --body "$(cat <<'EOF'
## Summary
<1-3 bullet points>

## Test plan
<what was tested>

Co-Authored-By: Claude <noreply@anthropic.com>
EOF
)"
```

When `--base` is provided (e.g., from orchestrate for phase PRs), the PR targets that branch instead of `<DEFAULT_BRANCH>`. This enables the integration branch model where phase PRs target `integrate/<feature>`.

Then, when the branch carries a ticket key (`caliper-ticket from-branch`), **REQUIRED SUB-SKILL:** Use ticket (write-back, event `pr-open`, with the PR URL).

### Step 9: Summary

Report: branch name, test results, files changed, commit hash, PR URL.

## Arguments

| Arg | Effect |
|-----|--------|
| (none) | Full workflow |
| `--docs` `-d` | Review docs only |
| `--quick` `-q` | Skip doc review |
| `--no-push` | Commit only |
| `--skip-tests` `-T` | Skip tests |
| `-m "..."` | Use provided message |
| `--base <branch>` | Target specific base branch for PR (default: `<DEFAULT_BRANCH>`) |

## Common Mistakes

| Mistake | Why It Matters |
|---------|----------------|
| Hardcoding `main` instead of `<DEFAULT_BRANCH>` | Some repos use `master` |
| Pushing unknown commits on local main | May push unintended WIP/experimental work |
| Using `--force` instead of `--force-with-lease` | Can overwrite others' work |
| Merging in /pr-create | Always stop at PR creation for external review |

## Integration

**Auto-invoked by:** orchestrate — after implementation-review passes

**Followed by:** pr-review — after bots and reviewers post feedback
