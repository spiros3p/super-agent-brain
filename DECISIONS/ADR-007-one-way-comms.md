# ADR-007 - One-way outbound notifications and local ticket ledger

**Status**: accepted

**Context**: Inbound chat bots and public webhooks expand the attack surface and risk unauthorized command injection.

**Decision**: Outbound notifications (Telegram or custom webhook via `scripts/ticket.sh`) are strictly one-way alerts categorized into `ACTION`, `REVIEW`, `BLOCKED`, and `INFO`. All ticket state is tracked locally in gitignored `TICKETS.md` (format in `TICKETS.example.md`) protected by `flock`. The human owner replies only inside the authenticated main orchestrator session with `<repo>#<YYYYMMDDHHMM> <answer>`.

**Consequences**: Zero inbound webhook attack surface; deterministic async human-in-the-loop tracking even when external notifications are disabled.
