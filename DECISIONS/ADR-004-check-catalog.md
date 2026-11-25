# ADR-004 - Check catalog: all disabled by default, human-enabled via PR

**Status**: accepted

**Context**: Autonomous background checks can create noise and burn tokens if enabled without human consent.

**Decision**: Every upkeep (`U1–U13`) and proactive (`P1–P8`) check in `CHECKS.md` ships `disabled`. Checks are enabled, tuned, or retired only through human-approved edits/PRs to `CHECKS.md`.

**Consequences**: Zero background token spend or surprise activity on a fresh workspace; full human control over recurring automation.
