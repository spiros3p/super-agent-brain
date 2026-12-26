# RUNBOOKS - Numbered, idempotent operational procedures

> Runbook = recipe system may execute (at `L3-lite`) or human may run by hand. Validate every runbook by hand once before it becomes `L3-lite` eligible. Every runbook idempotent. Changes to runbooks arrive via PRs.

Template: every `RB-0NN-*.md` contains Trigger / Preconditions / Steps / Verification / Rollback / Limits.

| ID | Runbook | L3-lite eligible | Validated by hand |
|---|---|---|---|
| RB-001 | Service restart | yes (once per incident) | no - validate first |
| RB-002 | Deploy rollback to last green | yes (once) | no - validate first |
| RB-003 | CDN / cache purge (prefix-scoped) | yes | no - validate first |
| RB-004 | Failed job re-run (infra failures only) | yes (once) | no - validate first |
| RB-005 | Disk cleanup | yes (once per day) | no - validate first |
| RB-006 | Strapi fleet (CMS fallback) deploy / restore / upgrade | no - owner-gated | no - skeleton, fill at first Strapi fork |
| QUEUE_PUMP_CRON | Per-repo queue pump cron setup (check U13) | n/a | reference |
