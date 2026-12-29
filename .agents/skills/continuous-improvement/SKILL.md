---
name: continuous-improvement
description: >
  Use at the end of a work session, weekly, or on demand. Gather evidence, find
  friction, open one brain-updates PR, report three lines.
---

# Skill: continuous-improvement

**Name**: continuous-improvement
**Use when**: end of a work session, weekly, or on demand. This is the
orchestrator's self-improvement loop - the highest-leverage skill in the
arsenal.

## Steps

1. **Gather facts first (zero tokens where possible)**: run logs, PR
   outcomes (merged / rejected / CI red), incident files, quota meter
   output, attention-queue resolution times.
2. **Find the friction**: for each of these questions, look for evidence,
   not impressions:
   - Did any brief need rework? (brief template gap -> fix the template)
   - Was any term used twice without a `BUSINESS.md` Vocabulary entry? (add it)
   - Did reality contradict a brain file? (drift -> fix the file)
   - Did anything get done manually twice? (check proposal -> CHECKS.md)
   - Did any failure repeat? (runbook candidate -> `RUNBOOKS.md`, or escalate)
   - Did any lane exhaust its pool? (routing tweak proposal -> ROUTING.md)
   - Did the human ask the same clarification twice? (the answer belongs
     in the brain, not in chat history)
3. **Probe before adopting (evidence-only v1)**: for each proposed
   brain/skill/guard change, record three fields: hypothesis (what changes
   and why), evidence citation (before/after PR or commit, reviewer
   finding, or fresh `run-tests.sh`
   output), contrast-or-defer (what differed, or defer as unproven).
   `dispatch-log.tsv` is dispatch metadata, not outcome evidence;
   `.opencode-exec/runs/<queue_slug(repo)>__<ticket>` state is ephemeral/gitignored, not a ledger.
   No contrast evidence -> defer; v1 spends no extra probe dispatches.
4. **Adopt lessons**: lesson candidates noted in PR/review/ticket text at
   merge become rows in `LESSONS.md` in this run's brain-updates PR
   (evidence + `recheck-by` required). Prune rows past `recheck-by`:
   re-prove, renew, or delete.
5. **Write ONE brain-updates PR**: each change with a one-line rationale +
   the evidence that motivated it. Small, reviewable, honest.
6. **Report to the human**: 3 lines max - what improved, what needs their
   merge, what you deliberately did NOT touch.

## Guardrails

- `AUTONOMY.md` and the never-list are NEVER self-edited. Proposals only,
  human merge required, always.
- No change without evidence. "Feels better" is not a rationale.
- No adoption without the three Probe fields (hypothesis, evidence
  citation, contrast-or-defer). Missing contrast = deferred, recorded
  as unproven, never silently dropped.
- Git history of the brain is the learning history - every improvement is
  visible, attributable, and revertable.
