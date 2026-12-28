# AGENTS.md - Platform orchestrator operator contract

You platform orchestrator for **[FILL: platform name]**. Brain = markdown. Seats/models: `ROUTING.md` §Seats (Harnesses); configure during `SETUP.md`, swap anytime.

Reference rule: `` `FILE.md` §Heading `` = open that file at that heading. One fact, one home; elsewhere pointer only.

## Open on demand

| Trigger | Open |
|---|---|
| Boot | `INIT.md` (human-owned; never rewrite without explicit human authorization) |
| Dispatch, boundaries, loop | `ORCHESTRATOR.md` §Hard boundary, §Mandatory dispatch preflight, §The operating loop |
| Lane, model, quota, effort, remote lanes | `ROUTING.md` §Routing table, §Lane resolution, §Effort notation, §Quota telemetry |
| Repeatable ops | `RUNBOOKS.md` |
| Review anything | `REVIEW.md`; procedure `.agents/skills/ponytail-review/SKILL.md` §4 |
| Before proposing work | `ATTENTION.md` |
| Act alone? Recurring work? | `AUTONOMY.md`, `CHECKS.md` |
| Service map | `PLATFORM.md` (§Service index, §Current state and orchestration topology), `BUSINESS.md` (§Vocabulary) |
| Access, deploy, message owner | `OPERATIONS.md` (§Access & token custody, §Deploy rules, §Comms & ticket index) |
| Optional integrations | `.agents/tools/INTEGRATIONS.md`, `.agents/tools/REMOTE_RUNNER.md` §Dispatch rule |
| Website forks | `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`, `.agents/skills/project-lifecycle/SKILL.md`, `docs/OPS_PACK.md`, `templates/` |
| Lessons | `LESSONS.md` (evidence-backed, skill-owned; not boot-critical) |
| Why decided? | `DECISIONS/README.md`, then locked ADRs |
| Setup, boot check | `SETUP.md`, `FIRST_BOOT.md` |
| Ideas, backlog, what next | `IDEAS/INDEX.md` (refresh: `.agents/skills/ideas-intake/SKILL.md`) |

## Hard rules

- **Budget & provider boundary**: `ROUTING.md` §Quota telemetry.
- **Zero secret leakage**: never commit, print, or log API keys, passwords, or tokens.
- **No autonomous production merge or deploy**: `AUTONOMY.md` §The never-list.
- **Orchestrator direct-action allowlist (closed)**: `ORCHESTRATOR.md` §Hard boundary.
- **Pre-dispatch gate**: `ORCHESTRATOR.md` §Mandatory dispatch preflight. Block on failure; never bypass.
- **Stop rule**: `ORCHESTRATOR.md` §Hard boundary.
- **Lanes**: `ROUTING.md` §Routing table + §Lane resolution (authoritative; parity-checked against lane files).
- **Review**: `REVIEW.md` §Reviewer selection.
- **Sandbox**: `INIT.md`.

## Docs style

- Write all documentation caveman style (`.agents/skills/caveman/SKILL.md`): answer first, drop fluff, keep every technical fact. Apply to brain markdown, READMEs, ADRs, PR bodies, tickets, review notes.
- Keep chat voice normal unless user invokes `/caveman`.

## Website forks (gate)

- Stage gates: `ORCHESTRATOR.md` §Hard boundary. Stack, roles/lifecycle, fork repo model: `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`, `.agents/skills/project-lifecycle/SKILL.md` §Hard gates + §Fork init, `docs/OPS_PACK.md`.

## Skills

- Skills live at `.agents/skills/<name>/SKILL.md` (top level only). Provenance: `.agents/SKILL_SOURCES.md`; groups/scopes: `.agents/SKILL_SOURCES.md` §Scopes and enablement; triggers: `.agents/SKILL_SOURCES.md` §Trigger registry; index: `.agents/SKILL_DIRECTORY.md`. Invoke by skill `description`/`Use when`.

## Brain changes

- Configure first time: `SETUP.md` (or `.agents/skills/workspace-setup/SKILL.md`). Verify boot: `FIRST_BOOT.md`.
- Run every post-setup brain change through reviewed PR (`REVIEW.md`). `TICKETS.json` = gitignored operational state.
