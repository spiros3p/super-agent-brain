# PLATFORM.md — Platform consistency standard

## Platform layout

(populate during SETUP.md: 1-paragraph platform architecture + repo interaction overview. Populated during `SETUP.md`.)

## Repo-type matrix

| Type | Services | Skill baseline | Extra docs floor |
|---|---|---|---|
| frontend | (populate during SETUP.md: e.g. web-app, landing-page) | framework skill + core chain (spec, implement, tdd, ponytail, ponytail-review, qa, browse) | + `docs/ARCHITECTURE.md` |
| backend / cms | (populate during SETUP.md: e.g. api-service, cms) | investigate, spec, implement, tdd, ponytail, ponytail-review, qa | + `docs/ARCHITECTURE.md` |
| automation / worker | (populate during SETUP.md: e.g. workflows, jobs) | minimal core chain + investigate | - |
| infra / utility | (populate during SETUP.md: e.g. infra, shared-lib) | minimal core chain | - |

Every active service, any type, maintain: `AGENTS.md` (with managed skills section), `CONTEXT.md`, `HANDOFF.md`, `docs/DEPLOYMENT.md`.

## Platform-wide rules

- Never symlink/share skills between platform root and children — each repo own materialized copies (use `.agents/skills/project-skill-picker/` and `.agents/skills/project-agent-skills-onboard/`).
- Child repos reference platform ops docs (`ACCESS.md`, `DEPLOY.md`, `RISK-LOG.md`, `COMMS.md`); never duplicate them.

## Consistency checklist (audit basis)

1. `AGENTS.md` exists, non-stub, carries managed skills section.
2. Docs floor present: `CONTEXT.md`, `HANDOFF.md`, `docs/DEPLOYMENT.md` (+ `docs/ARCHITECTURE.md` for frontend/backend repos).
3. Skill set matches repo-type matrix.
4. `CONTEXT.md` / `HANDOFF.md` stay current vs recent commits.
5. Deploy path/scripts documented for repo type.
6. Deploy authority matches `DEPLOY.md`; no child doc grants production deploy/merge to agent.
