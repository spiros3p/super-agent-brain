---
name: check-catalog-review
description: >
  Use when the human asks what checks to enable, disable, or change; at the
  monthly review; or when check evidence shows a trend. Propose CHECKS.md
  changes as PRs only.
---

# Skill: check-catalog-review

**Name**: check-catalog-review
**Use when**: the human asks "what should we enable / disable / change?" or
at the monthly review, or when a check's evidence shows a trend.

## Steps

1. Read `CHECKS.md` with fresh eyes: status, cadence, budgets, last-run
   evidence, cooldowns.
2. For each check, report one line: what it caught last, what it cost
   (tokens, attention), would we miss it?
3. Propose (as PRs to CHECKS.md, never by editing in place):
   - enable/disable flips with one-line rationale
   - cadence tuning (evidence: how often it found something)
   - budget adjustments
   - new check rows for anything done manually twice
   - retirement of checks that caught nothing across 4+ runs
4. The human merges or rejects. A merged PR is the decision.

## Guardrails

- Never enable a check on your own initiative - not once, not "temporarily".
- Never propose more than 5 catalog changes in one PR; batch review defeats
  attention economy.
- Respect cooldowns: a finding re-proposed within 4 weeks needs a >10%
  signal shift to be legitimate.
