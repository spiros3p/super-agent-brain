# ADR-006 - Authority model: L2-dev deploys, owner-only production

**Status**: accepted

**Context**: Requiring manual human merges for every `dev` branch iteration slows velocity, while allowing autonomous production deploys creates unacceptable risk.

**Decision**:
1. **`L2-dev` for development branches**: the orchestrator may merge feature PRs to `dev` in dev-capable repos only after all pre-merge gates in `AUTONOMY.md` pass (ticketed branch; CI informational since 8a per ADR-016 amendment; cross-family review clean; no never-list items; `RISK-LOG.md` entry).
2. **Owner-only production**: production PRs (`dev` -> `production`) are opened only after an explicit human request in the main chat and merged exclusively by the human owner.

**Consequences**: Fast autonomous iteration on `dev` with a hard human airgap protecting `production`.
