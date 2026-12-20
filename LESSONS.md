# LESSONS.md - Evidence-backed lessons adopted into the harness

Answer first: a lesson enters only with contrast evidence (before/after PR, reviewer finding, or test output) recorded in the `evidence` column. No evidence, no row. Owned by `.agents/skills/continuous-improvement/SKILL.md`: weekly run adopts candidates, prunes rows past `recheck-by`.

| date | lesson | evidence | adopted-in | recheck-by | status |
|---|---|---|---|---|---|
| 2026-12-19 | Pin the scanned head at merge time; a gate that re-reads state after scanning merges unscanned work | review of PR #7 (merge-gates-hardening) CHANGES-REQUESTED probe showed scan→merge TOCTOU; closed by `test-pr-provenance.sh` 10e + `auto-merge-deps.test.sh` pinned-head assertions | `scripts/pr-merge.sh` `--expect-head`; `scripts/auto-merge-deps.sh` passes scanned SHA | 2027-06-19 | active |
| 2026-12-20 | A spawned executor inherits its parent's open lock FDs; without closing them it keeps the parent's singleton lock held after the parent dies and wedges every later run | PR #18 (`queue-pump-safety`, merge `413a3af`) review/CHANGES-REQUESTED rounds: orphaned executor still held the pump flock; closed via `{PUMP_LOCK_FD}>&-` at spawn, pinned by `queue-pump.test.sh` section 7b (child-does-not-hold-pump-lock) | `scripts/queue-pump.sh` spawn redirection `{PUMP_LOCK_FD}>&-` | 2027-06-20 | active |
