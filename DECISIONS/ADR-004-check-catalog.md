# ADR-004 - Check catalog: status in CHECKS.md, human-enabled via PR

**Status**: accepted

**Context**: Autonomous background checks can create noise and burn tokens if enabled without human consent.

**Decision**: Check status lives in the `CHECKS.md` status column (single home — not restated here); U13 `enabled` is consistent with that column. Checks are enabled, tuned, or retired only through human-approved edits/PRs to `CHECKS.md`.

**Consequences**: Zero background token spend or surprise activity on a fresh workspace; full human control over recurring automation.
