# ADR-013 - dsh-superagent lineage: derived prototype, local brain, ports are copies

**Status**: accepted
**Date**: 2026-12-27
**Related**: ADR-001, ADR-002, ADR-009, ADR-010, ADR-011, `.agents/SKILL_SOURCES.md`, `IDEAS/raw/2026-11-25-glm5.3-Super-Agent-Workspace_Improvement_Playbook.md §6.2`, `IDEAS/raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C9`

**Context**: This repo (https://github.com/spiros3p/super-agent-brain) evolved project-agnostically from the Freddo Buddy platform orchestrator, using the dsh-superagent prototype as a seat and a design reference. Lineage was implicit: no ADR or doc linked the two repos, so what was inherited, what is original, and who owns what was unstated — and skills ported between sister repos carried no authority rule.

**Decision**:

1. **Repos**: this brain = https://github.com/spiros3p/super-agent-brain. Sister prototype = https://github.com/deepseek-ai/dsh-superagent-prototype (cited as Tier-2 sibling in the improvement playbook; URL verified reachable 2026-12-27).
2. **Derived from dsh-superagent**:
   - Attention-economy philosophy: governance in read-in-order markdown, token-cheap deterministic facts over model prose.
   - Harness/seat model: harnesses (`dsh`, `opencode`) are swappable seats reading the brain; brain outlives seats (developed here as ADR-001/ADR-002).
3. **Original here** (not inherited, owned by this repo):
   - Multi-repo brain over platform + client/service repos, with workspace registry and queue.
   - Lane model: named lanes, fallback chains, quota ladder, reviewer-diversity and provider guards (ADR-003/ADR-005).
   - Deterministic shell/Python guards + offline test suites enforcing brain rules mechanically.
   - Website product line, role/scope gates, lifecycle (ADR-010/ADR-011); zero-worktree queued execution (ADR-009).
4. **Ports are copies, divergence is local**:
   - Example: `ideas-intake` ported 2026-12-25 from `Freddo-Espresso-Buddy/freb-workspace-orchestrator` PR #108 (merge `adc7970263e8a9b5fccd41044b4163ff7402b877`); mechanics verbatim, examples/evals adapted to this brain (recorded in `.agents/SKILL_SOURCES.md`).
   - Each repo owns its brain. A port lands at a recorded commit, then evolves locally; no sync obligation and no upstream-tracking claim unless a provenance row says vendored-with-upstream. Using a repo as a seat (ADR-002) transfers no authority over this brain.
5. **Provenance duty**: vendored/ported skills carry a `.agents/SKILL_SOURCES.md` row (upstream URL + path + pulled commit + verified license, or explicit local/unverified with evidence). Unverifiable cells are marked unverified, never invented.

**Consequences**: Lineage is explicit and auditable; credit and license duties follow the provenance rows; future ports between sister repos need no new authority decision, only a provenance row and a local-adaptation note.

**Fallbacks**: If the sister prototype's direction conflicts with this brain, this brain's ADRs win here; divergence is recorded locally, never silently synced.

## Addendum (2026-12-27, audit-p0 L2)

`ideas-intake` was rewritten clean-room for AGPL distribution: `.agents/skills/ideas-intake/SKILL.md` was rewritten from a behavior checklist extracted from the `adc7970` port (hash-checked raw reads, Files registry, row types/statuses, implemented-never-enter-INDEX with delete-on-proof, dedupe-by-deliverable, suggest-next ranking, exact `IDEAS/INDEX.md` format), preserving behavior while replacing expression entirely; no upstream text is retained beyond functional formats. Two of three evals were rewritten as original scenarios (hash-match skip; implemented-row deletion). The "mechanics verbatim" claim in decision 4 above is superseded by this addendum; the body of this ADR is otherwise untouched. Provenance now local clean-room in `.agents/SKILL_SOURCES.md` (License: local, project AGPL).
