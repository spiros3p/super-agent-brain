# RB-001 - Service restart

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: 3 consecutive healthcheck failures on a service, no deploy in
  the last 2 hours.
- **Preconditions**: service identified by name; no active incident already
  holding a restart budget; not inside a deploy window.
- **Steps**:
  1. Confirm the trigger conditions from logs (not from memory).
  2. `ssh <server-alias>` then `docker compose restart <service>`
     [FILL: actual compose project path and service names at init].
  3. Wait 60s; run the healthcheck manually.
- **Verification**: healthcheck green twice, 30s apart; error rate in Sentry
  flat for 5 minutes.
- **Rollback**: a restart has no rollback; if the service will not come back
  up, escalate to the human immediately (this is a new incident, not a retry).
- **Limits**: once per incident per hour; never restart Postgres (SPOF - see
  `ARCHITECTURE.md`); never chain into RB-002 automatically.
