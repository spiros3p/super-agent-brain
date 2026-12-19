# LESSONS.md - Evidence-backed lessons adopted into the harness

Answer first: a lesson enters only with contrast evidence (before/after PR, reviewer finding, or test output) recorded in the `evidence` column. No evidence, no row. Owned by `.agents/skills/continuous-improvement/SKILL.md`: weekly run adopts candidates, prunes rows past `recheck-by`.

| date | lesson | evidence | adopted-in | recheck-by | status |
|---|---|---|---|---|---|
| 2026-12-19 | Pin the scanned head at merge time; a gate that re-reads state after scanning merges unscanned work | review of PR #7 (merge-gates-hardening) CHANGES-REQUESTED probe showed scan→merge TOCTOU; closed by `test-pr-provenance.sh` 10e + `auto-merge-deps.test.sh` pinned-head assertions | `scripts/pr-merge.sh` `--expect-head`; `scripts/auto-merge-deps.sh` passes scanned SHA | 2027-06-19 | active |
