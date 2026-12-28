# RB-004 - Failed job re-run

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: job (CI job, cron task, scheduled check) failed exactly once with infra-class error (network, timeout, quota, runner) - not logic error.
- **Preconditions**: failure log classifies infra; job idempotent (re-run cannot double-apply effects); no code changed between failure and re-run.
- **Steps**:
  1. Read failure log; write classification into ticket.
  2. Re-run via job system's native re-run (gh run rerun, scheduler
     re-trigger) (populate during SETUP.md: exact commands).
  3. Watch re-run to completion.
- **Verification**: job green; artifact/output present.
- **Rollback**: none - second infra failure parks job, files incident (logic failures never re-run at all).
- **Limits**: one re-run per job; never re-run jobs mutating external state non-idempotently (payments, sends).
