---
name: task-intake
description: >
  Use when any trigger arrives (human request, enabled check, CI event, or
  in-flight follow-up). Deduplicate, classify autonomy strength, open one
  ticket, assemble the brief.
---

# Skill: task-intake

**Name**: task-intake
**Use when**: any trigger arrives (human request, enabled check, CI event,
or an in-flight follow-up).

## Steps

1. **Deduplicate**: compute the trigger's identity (source + event ID +
   subject). If a ticket already exists for it, route the new event to that
   ticket and stop. Never spawn duplicates.
2. **Classify strength** (`AUTONOMY.md`): explicit (allowed human asked) /
   inferred (rule or check matched) / not-admitted (ignore, log).
3. **Decide the outcome** - accept / stop / ignore / unavailable:
   - accept -> ticket created, continue.
   - stop / ignore -> record one line in the digest; do not act.
   - unavailable (quota exhausted / dependency down) -> park in queue,
     surface in the next digest.
   Decide light triage yourself on the dsh orchestrator loop
   (`opencode-go/deepseek-v4.1-flash` high). For an ambiguous or structured
   decision, dispatch the read-only opencode `plan` executor on the
   `decisions` lane (`opencode-go/step-5` high default;
   `nvidia/minimaxai/minimax-m3.1-flash` thinking fallback).
4. **Open the ticket**: short name (kebab-case, becomes the branch suffix),
   lane, service(s), priority, origin strength.
5. **Assemble the brief** (see executor-dispatch): Mandate header, context
   pack, acceptance criteria, constraints.
6. Confirm to the requester in one line, then go silent until delivery.

## Guardrails

- One trigger = at most one ticket, ever.
- Never accept work above the current autonomy level.
- If the trigger's intent is ambiguous, ask ONE clarifying question - do not
  guess and do not ask more than once.
