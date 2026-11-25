# TICKETS.example.md - Ticket index format

Tracked format reference. The live file is `TICKETS.md`, which is listed in `.gitignore` and never committed. Copy the header when starting a fresh index.

| Ticket | Cat | Status | Opened | Branch | Summary | Action | Links | Msg ID | Reminded | Answered | Closed |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `web-app#202611251200` | REVIEW | open | 2026-11-25 12:00 | `opencode/fix-header` | header layout fix deployed to dev | verify `/ ` on dev | PR #12 | 1 | - | - | - |
| `api-service#202611251215` | ACTION | answered | 2026-11-25 12:15 | `opencode/webhook-cfg` | webhook secret needed in dev CI | add `WEBHOOK_SECRET` in GitHub Actions | PR #8 | 2 | - | 2026-11-25 12:30 | - |

Rules:
- One row per ticket; no duplicates.
- `INFO` messages are not ticketed.
- Never put secret values in summary, action, or links.
- Statuses: `open`, `answered`, `closed`, `unsent`, `stale`.
- `Branch` joins the ticket to `opencode/<short>` and `.opencode-exec/<short>/`.
- All `TICKETS.md` access takes `flock` on `TICKETS.md.lock`.
