# RB-004 - Failed job re-run

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: a job (CI job, cron task, scheduled check) failed exactly once
  with an infrastructure-class error (network, timeout, quota, runner) - not
  a logic error.
- **Preconditions**: the failure log classifies as infra; the job is
  idempotent (re-running cannot double-apply effects); no code changed
  between failure and re-run.
- **Steps**:
  1. Read the failure log; write the classification into the ticket.
  2. Re-run via the job system's native re-run (gh run rerun, scheduler
     re-trigger) [FILL: exact commands at init].
  3. Watch the re-run to completion.
- **Verification**: job green; artifact/output present.
- **Rollback**: none - a second infra failure parks the job and files an
  incident (logic failures never re-run at all).
- **Limits**: one re-run per job; never re-run jobs that mutate external
  state non-idempotently (payments, sends).
