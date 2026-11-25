# ADR-008 - Preemptive red-CI auto-fix on dev (bounded to 2 attempts)

**Status**: accepted

**Context**: When a merged `dev` PR breaks `dev` CI or deployment, waiting passively for the owner wastes a cycle on a regression the agent just introduced.

**Decision**: A red `dev` CI run or failed `dev` deploy caused by our merged change triggers an immediate `build` fix dispatch, external `review`, merge, and redeploy — bounded to at most 2 attempts per failure signature (`attempts=N` recorded in `TICKETS.md` before dispatch). After 2 failed attempts, the ticket parks as `BLOCKED` with the exact failure log.

**Consequences**: Self-healing `dev` pipeline without infinite retry loops.
