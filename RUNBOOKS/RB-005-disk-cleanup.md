# RB-005 - Disk cleanup

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: disk usage above 85% on the server.
- **Preconditions**: largest consumers identified by `du` before deleting
  anything; nothing outside the safe-to-delete list is touched.
- **Steps**:
  1. `df -h` then `du` the usual suspects [FILL: paths at init - build
     caches, old logs, Docker images/containers, tmp dirs].
  2. Delete ONLY from the safe list; prune dangling Docker data
     (`docker system prune -f` only if it is on the safe list).
  3. Re-check usage.
- **Verification**: usage below 80%; all services still healthy.
- **Rollback**: none (deletions are permanent) - which is exactly why the
  safe list is short, explicit, and human-approved.
- **Limits**: once per day; if usage rises again within 24h, file an
  incident instead of cleaning again (something is leaking).
