# RB-005 - Disk cleanup

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: disk usage >85% server.
- **Preconditions**: identify largest consumers via `du` before deleting anything; touch nothing outside safe-to-delete list.
- **Steps**:
  1. `df -h` then `du` usual suspects (populate during SETUP.md: paths -
     build caches, old logs, Docker images/containers, tmp dirs).
  2. Delete ONLY from safe list; prune dangling Docker data
     (`docker system prune -f` only if it is on the safe list).
  3. Re-check usage.
- **Verification**: usage <80%; all services healthy.
- **Rollback**: none (deletions permanent) — why safe list short, explicit, human-approved.
- **Limits**: once/day; if usage rises again within 24h, file incident instead of cleaning again (leak).
