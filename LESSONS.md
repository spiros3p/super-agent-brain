# LESSONS.md - Evidence-backed lessons adopted into the harness

Answer first: lesson enters only with contrast evidence (before/after PR, reviewer finding, or test output) recorded in `evidence` column. No evidence, no row. Owned by `.agents/skills/continuous-improvement/SKILL.md`: weekly run adopts candidates, prunes rows past `recheck-by`.

| date | lesson | evidence | adopted-in | recheck-by | status |
|---|---|---|---|---|---|
| 2026-12-19 | Pin scanned head at merge time; gate re-reading state after scanning merges unscanned work | PR #7 (merge-gates-hardening) CHANGES-REQUESTED probe showed scan→merge TOCTOU; closed by `test-pr-provenance.sh` 10e + `auto-merge-deps.test.sh` pinned-head assertions | `scripts/pr-merge.sh` `--expect-head`; `scripts/auto-merge-deps.sh` passes scanned SHA | 2027-06-19 | active |
| 2026-12-20 | Spawned executor inherits parent's open lock FDs; without closing them, keeps parent's singleton lock held after parent dies, wedges every later run | PR #18 (`queue-pump-safety`, merge `413a3af`) review/CHANGES-REQUESTED rounds: orphaned executor still held pump flock; closed via `{PUMP_LOCK_FD}>&-` at spawn, pinned by `queue-pump.test.sh` section 7b (child-does-not-hold-pump-lock) | `scripts/queue-pump.sh` spawn redirection `{PUMP_LOCK_FD}>&-` | 2027-06-20 | active |
