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
   - Was any term used twice without a GLOSSARY entry? (add it)
   - Did reality contradict a brain file? (drift -> fix the file)
   - Did anything get done manually twice? (check proposal -> CHECKS.md)
   - Did any failure repeat? (runbook candidate -> RUNBOOKS/, or escalate)
   - Did any lane exhaust its pool? (routing tweak proposal -> ROUTING.md)
   - Did the human ask the same clarification twice? (the answer belongs
     in the brain, not in chat history)
3. **Write ONE brain-updates PR**: each change with a one-line rationale +
   the evidence that motivated it. Small, reviewable, honest.
4. **Report to the human**: 3 lines max - what improved, what needs their
   merge, what you deliberately did NOT touch.

## Guardrails

- `AUTONOMY.md` and the never-list are NEVER self-edited. Proposals only,
  human merge required, always.
- No change without evidence. "Feels better" is not a rationale.
- Git history of the brain is the learning history - every improvement is
  visible, attributable, and revertable.
