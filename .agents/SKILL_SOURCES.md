# SKILL_SOURCES.md - Vendored skill provenance

Every skill vendored under `.agents/skills/` record upstream repo, pulled commit, verified license here. Local-only skills (origin `local`) live here, no upstream row needed. Verified 2026-12-16.

| Skill | Local path | Upstream URL | Upstream path | Pulled commit | License (verified) | Adaptation |
|---|---|---|---|---|---|---|
| frontend-design | `.agents/skills/frontend-design` | https://github.com/anthropics/skills | `skills/frontend-design/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Vendored as-is (`SKILL.md` + `LICENSE.txt`) |
| webapp-testing | `.agents/skills/webapp-testing` | https://github.com/anthropics/skills | `skills/webapp-testing/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Narrow Playwright e2e, tester lane; keep `scripts/with_server.py`, license; no examples vendored |
| qa-only | `.agents/skills/qa-only` | https://github.com/garrytan/gstack | `qa-only/` | `0018547dc8ae41c72dc3097e510484362f064f0d` | MIT (`/LICENSE`, Copyright (c) 2026 Garry Tan; copy in skill dir) | Adapted: remove gstack runtime preamble/helper binaries; keep report-only doctrine, evidence rules, probe flow, self-contained |
| i18n-localization | `.agents/skills/i18n-localization` | https://github.com/alirezarezvani/claude-skills | `engineering/skills/i18n-localization/` | `40b19f35dbeb989f87fae219f700cbc7af635a61` | MIT (`/LICENSE`, Copyright (c) 2025 Alireza Rezvani; copy in skill dir) | Vendored as-is (`SKILL.md`, assets, references, scripts, license) |

## Selection notes

- Never vendor license-incompatible skills: verify permissive license at pull time or drop, re-pick. Drop `accessibility-engineering` in selection; not vendored.
- Deferred, not vendored yet:
  - SEO skills: after lifecycle SEO checklist lands.
  - Cloudflare skills: at first fork scaffold.
  - WordPress skills: at first WordPress fork.
- Refresh row: fetch new default-branch HEAD, re-check license, update commit/files, update table same PR.
- Local skill ported from sister repo: `ideas-intake` (`.agents/skills/ideas-intake/`) ported 2026-12-25 from `Freddo-Espresso-Buddy/freb-workspace-orchestrator` PR #108 (merge `adc7970263e8a9b5fccd41044b4163ff7402b877`); mechanics verbatim, adapt examples/evals to this brain, own locally thereafter.

## Scopes and enablement

Single home scope/enablement state.

Skill groups: setup/onboarding; orchestrator loop (intake, ideas-intake, dispatch, catalog review, continuous improvement); website lifecycle (+ vendored frontend-design, webapp-testing, qa-only, i18n-localization); design interview (grill-me, grilling); simplify/review (ponytail, ponytail-review); compression voice (caveman).

- `platform`: this brain, `.agents/skills/`.
- `child`: each child repo own service-specific skills.
- `user`: home index `~/.agents/SKILL_DIRECTORY.md` (see `.agents/skills/project-skill-picker/SKILL.md`, `.agents/skills/project-agent-skills-onboard/SKILL.md`).
- Default: enable in scope. Opt out only via `disabled:` list here; empty today, none disabled.

## Trigger registry

Match model-side v1: no runtime matcher/loader; model apply table vs each skill frontmatter description.

| Skill | Trigger | Signal |
|---|---|---|
| caveman | keyword | `/caveman`, "caveman mode", "be brief", "less tokens"; stay on until "stop caveman" or "normal mode" |
| check-catalog-review | task | Human ask which checks enable, disable, change; monthly review; check-evidence trend |
| continuous-improvement | task | End work session, weekly, on demand |
| executor-dispatch | task | Accepted brief ready: enqueue, brief, launch executor |
| frontend-design | task | Build new UI or reshape existing UI; visual design, typography choices |
| grill-me | keyword | Explicit `/grill-me` only (`disable-model-invocation: true`); sharpen plan/design |
| grilling | keyword | Any "grill" trigger phrase; user wants thinking stress-tested |
| i18n-localization | task | Add UI text, add/ship language, review translation files |
| ideas-intake | task, path | Files dropped/edited in `IDEAS/raw/`; index/refresh IDEAS; ask what to work on next |
| ponytail | task, keyword | Any coding task; "ponytail", "be lazy", "simplest solution", "yagni", over-engineering/bloat complaints |
| ponytail-review | keyword | "review this", "code review", "review the last commit", "review my PR", "is this over-engineered", `/ponytail-review` |
| project-agent-skills-onboard | task | Materialize chosen skills into target project (pairs with project-skill-picker) |
| project-lifecycle | task | Website fork work: stage gates, fork init, design/build/test roles |
| project-skill-picker | task | Pick skills for new project from home lite index |
| qa-only | keyword | "qa report only", "test but do not fix" |
| task-intake | task | Any intake trigger arrive: human request, enabled check, CI event, in-flight follow-up |
| webapp-testing | task | Add/run Playwright e2e coverage for site forks (journeys, forms, language switching, SEO) |
| workspace-setup | keyword | "set up workspace", "run setup", "initialize workspace", `/workspace-setup` |
