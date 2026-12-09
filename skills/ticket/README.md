# ticket

Reads a Jira Cloud issue and hands a brief to `design`. Read-only in this version.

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

## Use

`/caliper:ticket PROJ-123`, or just mention a key or a `/browse/PROJ-123` URL in a request.

## Helper

`bin/caliper-ticket` is pure text handling, no network: `keys`, `branch`, `from-branch`.
