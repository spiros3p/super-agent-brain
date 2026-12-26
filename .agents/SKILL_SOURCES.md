# SKILL_SOURCES.md - Vendored skill provenance

Every skill vendored under `.agents/skills/` records its upstream repository, pulled commit, and verified license here. Local-only skills (origin `local`) live in this repo and need no upstream row. Verified 2026-12-16.

| Skill | Local path | Upstream URL | Upstream path | Pulled commit | License (verified) | Adaptation |
|---|---|---|---|---|---|---|
| frontend-design | `.agents/skills/frontend-design` | https://github.com/anthropics/skills | `skills/frontend-design/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Vendored as-is (`SKILL.md` + `LICENSE.txt`) |
| webapp-testing | `.agents/skills/webapp-testing` | https://github.com/anthropics/skills | `skills/webapp-testing/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Narrowed to Playwright e2e for the tester lane; kept `scripts/with_server.py` and license; examples not vendored |
| qa-only | `.agents/skills/qa-only` | https://github.com/garrytan/gstack | `qa-only/` | `0018547dc8ae41c72dc3097e510484362f064f0d` | MIT (`/LICENSE`, Copyright (c) 2026 Garry Tan; copy in skill dir) | Adapted: removed gstack runtime preamble/helper binaries; kept report-only doctrine, evidence rules, and probe flow as a self-contained skill |
| i18n-localization | `.agents/skills/i18n-localization` | https://github.com/alirezarezvani/claude-skills | `engineering/skills/i18n-localization/` | `40b19f35dbeb989f87fae219f700cbc7af635a61` | MIT (`/LICENSE`, Copyright (c) 2025 Alireza Rezvani; copy in skill dir) | Vendored as-is (`SKILL.md`, assets, references, scripts, license) |

## Selection notes

- License-incompatible skills are never vendored: verify a permissive license at pull time or drop and re-pick. `accessibility-engineering` was dropped during selection and is not vendored.
- Deferred, not vendored yet:
  - SEO skills: after the lifecycle SEO checklist lands.
  - Cloudflare skills: at first fork scaffold.
  - WordPress skills: at first WordPress fork.
- To refresh a row: fetch the new default-branch HEAD, re-check the license, update the commit and files, and update this table in the same PR.
- Local skill ported from sister repo: `ideas-intake` (`.agents/skills/ideas-intake/`) ported 2026-12-25 from `Freddo-Espresso-Buddy/freb-workspace-orchestrator` PR #108 (merge `adc7970263e8a9b5fccd41044b4163ff7402b877`); mechanics verbatim, examples/evals adapted to this brain, locally owned thereafter.

## Scopes and enablement

Single home for scope/enablement state.

- `platform`: this brain, `.agents/skills/`.
- `child`: each child repo owns its service-specific skills.
- `user`: home index `~/.agents/SKILL_DIRECTORY.md` (see `.agents/skills/project-skill-picker/SKILL.md`, `.agents/skills/project-agent-skills-onboard/SKILL.md`).
- Default: enabled in its scope. Opt-outs only via `disabled:` list here; empty today, none disabled.
