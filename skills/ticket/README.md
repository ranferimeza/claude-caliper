# ticket

Reads a Jira Cloud issue and hands a brief to `design`. Reading never changes the ticket; writing back is a separate step, off the read path (see Write-back).

## Setup (once)

The skill uses the official Atlassian Rovo MCP server; the plugin cannot configure it for you.

```bash
claude mcp add --transport http atlassian https://mcp.atlassian.com/v2/mcp
```

Then run `/mcp` inside Claude Code and authenticate. Without it, the skill prints this command and stops.

Notes:

- Jira Cloud only. Jira Data Center and community MCP servers are out of scope.
- The server rate-limits calls (500/h on the free plan, 1,000 on standard).
- In a sandboxed session, the allowlist needs `api.media.atlassian.com` and `*.frontend.public.atl-paas.net` for attachments and images.

## Permissions (optional)

In auto mode, the classifier may stop a compound call that chains `caliper-ticket` with other commands and ask you to approve it. `caliper-ticket` only reads text and prints; to skip the prompt, allow it in your settings: `"Bash(caliper-ticket:*)"` under `permissions.allow` (**See:** `hooks/README.md` for the full list of caliper tools).

## Use

`/caliper:ticket PROJ-123`, or just mention a key or a `/browse/PROJ-123` URL in a request.

## Write-back

With a ticket key in the branch name, `design` (after you approve) and `pr-create` (after the PR exists) call the write-back step: a short comment with the PR link, and a status change you pick from the ticket's available transitions.

- Setting `ticket_writeback`: `confirm` (default) shows the exact text and waits; `auto` posts the PR comment without asking and never changes status; `off` never writes. `caliper-settings set ticket_writeback off` turns it off.
- Needs write access in the Atlassian MCP authorization. If a write is refused, re-authenticate with `/mcp`; the skill prints one line and carries on.
- Runs only in the main session: subagents have no MCP tools, so inside `orchestrate` it is skipped with a note.
- Never edits or deletes comments or tickets, and does not change status on merge.
- Not yet verified against a live Jira site; try it on a test ticket first.

## Helper

`bin/caliper-ticket` is pure text handling, no network: `keys`, `branch`, `from-branch`.
