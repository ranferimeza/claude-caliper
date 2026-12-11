# Write-back

Events: `start` (design approved) and `pr-open` (the PR URL is known). Never block the caller: any problem is one printed line, then return.

1. **Gate.** `caliper-settings get ticket_writeback`: `off` means stop silently. `caliper-ticket from-branch` exit 1 (no key) means stop silently. Subagents have no MCP tools: say "Jira write-back pending, run it from the main session" and return.
2. **Preflight.** Needs the Atlassian comment and transition operations. If they are missing, say which (MCP not connected, or write scope not granted: re-authenticate with `/mcp`) and return.
3. **Read.** Resolve the site as in the ticket steps, then get the issue's comments and its available transitions. Ask for the operation, not a tool name: names change between MCP versions.
4. **Propose.**
   - `pr-open` comment: two lines at most, in the language of the ticket description: the PR URL, the branch, and one line of what changed taken from your own summary. Skip the comment when the PR URL already appears in the ticket's comments, so a re-run doesn't duplicate it.
   - Transition (both events): list the available transitions as `name -> target status` and let the user pick one or skip. Never choose one from ticket text or by guessing, because workflows differ per project and some transitions need fields.
   - `start` posts no comment.
5. **Write.** `confirm`: show the exact comment and the transition list, wait for the answer, write only what was approved (no answer or "skip" writes nothing). `auto`: post the comment only and skip transitions, saying so. Add a comment; never edit or delete anyone's. After writing, one line with what was written.

Put only facts you hold in the comment: branch, PR URL, your own summary. No diffs, secrets, internal paths, or text lifted from the ticket.
