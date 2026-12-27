# ADR-014 - License: AGPL-3.0-only community + commercial by separate agreement

**Status**: accepted
**Date**: 2026-12-27
**Related**: ADR-012 (superseded), IDEA-053, `LICENSE`, `COMMERCIAL.md`, `IDEAS/raw/2026-12-24-dh-super-agent-brain-productization.md §3.2`, `IDEAS/raw/2026-12-25-dsh-market-analogues-super-agent-brain-repo.md §1.2, §7`

**Context**: ADR-012 revisit gate fired — owner decision 2026-12-27 (IDEA-053 decided; epic `epics/audit-p0/PLAN.md`, Qwen consultation adopted by owner). History: dh plan §3.2 and market survey recommended a permissive community license (Apache-2.0) with commercial restrictions only in hosted/enterprise layers, noting MITNC-1.0 enterprise legal-review friction; ADR-012 kept MITNC-1.0 for v0.1.0 and deferred the trade-off to this re-review. Owner directive instead: AGPL-3.0-only community edition + commercial license by separate agreement.

**Decision**: License switches from MITNC-1.0 to AGPL-3.0-only for post-change HEAD, with a commercial license available by separate agreement (no pricing published; terms negotiated individually — `COMMERCIAL.md`). AGPL-3.0-only, not AGPL-3.0-or-later: owner controls any future version grant, and the commercial side is a private agreement (no invented SPDX identifier for it). The v0.1.0 tag/release remains MITNC-1.0 — that grant is irrevocable for copies obtained under it. Forks/snapshots from post-change HEAD are AGPL-3.0-only; earlier snapshots keep the license they were obtained under. Pricing deferred, not published.

**Consequences**: Inbound = outbound (see `CONTRIBUTING.md`): contributions submitted under AGPL-3.0-only, and the project may license the same contributions under alternative/commercial terms. Vendored permissive MIT/Apache-2.0 skill licenses remain compatible downstream into AGPL; upstream notices retained in skill dirs (`.agents/SKILL_SOURCES.md`). Known gap: `ideas-intake` is a verbatim port from an unlicensed upstream — clean-room rewrite (epic step L2) must land before this change merges to `main`. IDEA-053 closed by this ADR; IDEA-029 pricing stays deferred.
