# RB-001 - Service restart

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: 3 consecutive healthcheck failures on service, no deploy in last 2 hours.
- **Preconditions**: service identified by name; no active incident already holding restart budget; not inside deploy window.
- **Steps**:
  1. Confirm trigger conditions from logs (not from memory).
  2. `ssh <server-alias>` then `docker compose restart <service>`
     (populate during SETUP.md: actual compose project path and service names).
  3. Wait 60s; run healthcheck manually.
- **Verification**: healthcheck green twice, 30s apart; Sentry error rate flat 5 minutes.
- **Rollback**: restart has no rollback; if service will not come back up, escalate to human immediately (new incident, not retry).
- **Limits**: once per incident per hour; never restart Postgres (SPOF - see `ARCHITECTURE.md`); never chain into RB-002 automatically.
