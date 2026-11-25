# PLATFORM.md — Platform consistency standard

## Platform layout

[FILL: 1-paragraph overview of your platform architecture and how your repositories interact. Populated during `SETUP.md`.]

## Repo-type matrix

| Type | Services | Skill baseline | Extra docs floor |
|---|---|---|---|
| frontend | [FILL: e.g. web-app, landing-page] | framework skill + core chain (spec, implement, tdd, ponytail, ponytail-review, qa, browse) | + `docs/ARCHITECTURE.md` |
| backend / cms | [FILL: e.g. api-service, cms] | investigate, spec, implement, tdd, ponytail, ponytail-review, qa | + `docs/ARCHITECTURE.md` |
| automation / worker | [FILL: e.g. workflows, jobs] | minimal core chain + investigate | - |
| infra / utility | [FILL: e.g. infra, shared-lib] | minimal core chain | - |

Every active service regardless of type maintains: `AGENTS.md` (with managed skills section), `CONTEXT.md`, `HANDOFF.md`, and `docs/DEPLOYMENT.md`.

## Platform-wide rules

- Skills are never symlinked or shared between the platform root and children — each repo owns its materialized copies (use `.agents/skills/project-skill-picker/` and `.agents/skills/project-agent-skills-onboard/`).
- Child repos reference platform operations docs (`ACCESS.md`, `DEPLOY.md`, `RISK-LOG.md`, `COMMS.md`); they never duplicate them.

## Consistency checklist (audit basis)

1. `AGENTS.md` exists, non-stub, carries a managed skills section.
2. Docs floor present: `CONTEXT.md`, `HANDOFF.md`, `docs/DEPLOYMENT.md` (+ `docs/ARCHITECTURE.md` for frontend and backend repos).
3. Skill set matches the repo-type matrix.
4. `CONTEXT.md` / `HANDOFF.md` are current relative to recent commits.
5. Deploy path and scripts are documented for the repo type.
6. Deploy authority matches `DEPLOY.md`; no child doc grants production deploy/merge to an agent.
