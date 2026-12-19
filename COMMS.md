# COMMS.md - Outbound notifications and ticket index

> Outbound notifications (Telegram / webhook via `scripts/ticket.sh`) are **optional** and disabled until configured during `SETUP.md`. Even without an external webhook, `TICKETS.json` works locally as your structured action/review/blocked ledger.

Answer first: outbound notifications are one-way (inform only). The owner replies in the main orchestrator chat with `<repo>#<YYYYMMDDHHMM> <answer>`. Outbound channels never authorize production or scope.

## Categories

| Category | Use | Ticketed in `TICKETS.json` |
|---|---|---|
| `ACTION` | Owner must do something: merge a prod PR, create a secret, approve an R2/R3 action | yes |
| `REVIEW` | Dev deploy or PR ready for human verification | yes |
| `BLOCKED` | Agent needs a decision, missing credential, or scope clarification | yes |
| `INFO` | Digest, completed background check, FYI | no |

## Ticket ID format

`<repo>#<YYYYMMDDHHMM>` in your configured timezone (default `UTC` or `TZ`), lowercase repo name:

- `web-app#202611251200`
- Same repo and minute: `-2`, `-3`
- Generated via `scripts/ticket.sh`, never hand-numbered.

## Reply protocol

Owner replies in the **main orchestrator chat**:
`<ticket-id> <answer>` (e.g. `web-app#202611251200 approved`).
The orchestrator records the reply via `scripts/ticket.sh reply <ticket-id> "<answer>"`, executes the unblocked step, and closes the ticket via `scripts/ticket.sh close <ticket-id>`.
