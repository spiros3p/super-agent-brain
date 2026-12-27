# SKILL_SOURCES.md - Vendored skill provenance

Every skill under `.agents/skills/` has a row here: upstream repo + pulled commit + verified license, or explicit `local`/`unverified` with evidence stem. Never invent upstream/commit/license. Verified 2026-12-16; re-verified 2026-12-27 (productize S2: rows completed for every skill dir; checks = SKILL.md frontmatter, LICENSE files in dir, this repo `git log --diff-filter=A/--follow` per dir, `.agents/SKILL_DIRECTORY.md` + `~/.agents/SKILL_DIRECTORY.md` locators (home tree is not a git repo), upstream clones blob-compared where reachable).

| Skill | Local path | Upstream URL | Upstream path | Pulled commit | License (verified) | Adaptation |
|---|---|---|---|---|---|---|
| frontend-design | `.agents/skills/frontend-design` | https://github.com/anthropics/skills | `skills/frontend-design/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Vendored as-is (`SKILL.md` + `LICENSE.txt`) |
| webapp-testing | `.agents/skills/webapp-testing` | https://github.com/anthropics/skills | `skills/webapp-testing/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` | Apache-2.0 (`LICENSE.txt` in skill dir) | Narrow Playwright e2e, tester lane; keep `scripts/with_server.py`, license; no examples vendored |
| qa-only | `.agents/skills/qa-only` | https://github.com/garrytan/gstack | `qa-only/` | `0018547dc8ae41c72dc3097e510484362f064f0d` | MIT (`/LICENSE`, Copyright (c) 2026 Garry Tan; copy in skill dir) | Adapted: remove gstack runtime preamble/helper binaries; keep report-only doctrine, evidence rules, probe flow, self-contained |
| i18n-localization | `.agents/skills/i18n-localization` | https://github.com/alirezarezvani/claude-skills | `engineering/skills/i18n-localization/` | `40b19f35dbeb989f87fae219f700cbc7af635a61` | MIT (`/LICENSE`, Copyright (c) 2025 Alireza Rezvani; copy in skill dir) | Vendored as-is (`SKILL.md`, assets, references, scripts, license) |
| caveman | `.agents/skills/caveman` | https://github.com/JuliusBrussee/caveman | `skills/caveman/` | unverified (closest `2178ed6495c3c0ecd7d037e60acf3b1d0c554b97`) | Apache-2.0 (upstream `LICENSING.md`/`LICENSE` at pull era; pre-3.0.0 MIT parts retained under `LICENSE-MIT`; no license copy vendored locally) | Adapted at import: `/caveman ultra`/`wenyan` alias sentence dropped. Evidence: imported in `032b3a02b3034ff2c643faf4ad8af2db14d6a991`; local blob matches no upstream blob; closest upstream path version is `2178ed6` (2026-10-05, last touch before import), differing only by that sentence. Exact pull commit unverified — checked frontmatter (no license field), dir (no LICENSE), this repo log, home/local directories (locator only), upstream path history |
| grill-me | `.agents/skills/grill-me` | https://github.com/mattpocock/skills | `skills/productivity/grill-me/` | `fcf0071560d32913c9d4f820e0d7ca467c881619` | MIT (Copyright (c) 2026 Matt Pocock; copy now in skill dir as `LICENSE`, ex-`productivity-LICENSE`) | Vendored as-is (alias invoking `grilling`); blob-identical to upstream from `fcf0071` (2026-08-15) through import-era HEAD. Imported in `032b3a0` |
| grilling | `.agents/skills/grilling` | https://github.com/mattpocock/skills | `skills/productivity/grilling/` | unverified (closest `7739eaed7f8f3915437a8def198a6d0d7206dbc7`) | MIT (Copyright (c) 2026 Matt Pocock; copy now in skill dir as `LICENSE`, ex-`productivity-LICENSE`) | Adapted at import: one phrase (`not this one` → `not this round`). Evidence: imported in `032b3a0`; local blob matches no upstream blob; closest upstream path version is `7739eae` (2026-10-29), differing only by that phrase. Exact pull commit unverified — checked frontmatter (no license field), dir (no LICENSE), this repo log, directories (locator only), upstream path history |
| ponytail | `.agents/skills/ponytail` | https://github.com/DietrichGebert/ponytail | `skills/ponytail/` | `df9e89941d50419fd5bcf1de41e28097f1db49b2` | MIT (frontmatter `license: MIT`; upstream `/LICENSE` Copyright (c) 2026 DietrichGebert at pull era; no license copy vendored locally) | Vendored as-is at import; blob-identical to upstream from `df9e899` (2026-10-16), unchanged at import-era HEAD `ebd8654`. Imported in `032b3a0` |
| ponytail-review | `.agents/skills/ponytail-review` | https://github.com/DietrichGebert/ponytail | `skills/ponytail-review/` | `2a1fe842d078cf66ec7f3e6096a8ca4279c2cad7` | MIT (upstream `/LICENSE` Copyright (c) 2026 DietrichGebert at pull era; no license copy vendored locally) | Import blob-identical to upstream from `2a1fe84` (2026-10-08) until after import; locally adapted 2026-12-21 (`8e70dad`, scoped review strategy) — current file diverges from upstream by design. Imported in `032b3a0` |
| ideas-intake | `.agents/skills/ideas-intake` | https://github.com/Freddo-Espresso-Buddy/freb-workspace-orchestrator | `—` (upstream in-repo path unverified) | `adc7970263e8a9b5fccd41044b4163ff7402b877` (PR #108 merge, per selection note below) | unverified (no LICENSE file in dir, no license frontmatter; checked both 2026-12-27) | Ported 2026-12-25 in `6c2bc7feae52b04e6115a35ccea903501e19e073`; mechanics verbatim, examples/evals adapted; local-origin thereafter (see ADR-013) |
| check-catalog-review | `.agents/skills/check-catalog-review` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0` (initial release); `local` row in `.agents/SKILL_DIRECTORY.md` |
| continuous-improvement | `.agents/skills/continuous-improvement` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md`; edited locally since (e.g. `4e94fa3`) |
| executor-dispatch | `.agents/skills/executor-dispatch` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-agent-skills-onboard | `.agents/skills/project-agent-skills-onboard` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories (`~/.agents` locator `~/.agents/skills/project-agent-skills-onboard`, content retained here) |
| project-lifecycle | `.agents/skills/project-lifecycle` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `8469e3dc62e16a40b9a275f53ae0f48aa16afd47` (2026-12-16) with ADR-010/011 as stated source; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-skill-picker | `.agents/skills/project-skill-picker` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories |
| task-intake | `.agents/skills/task-intake` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| workspace-setup | `.agents/skills/workspace-setup` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |

## Selection notes

- Never vendor license-incompatible skills: verify permissive license at pull time or drop, re-pick. Drop `accessibility-engineering` in selection; not vendored.
- Deferred, not vendored yet:
  - SEO skills: after lifecycle SEO checklist lands.
  - Cloudflare skills: at first fork scaffold.
  - WordPress skills: at first WordPress fork.
- Refresh row: fetch new default-branch HEAD, re-check license, update commit/files, update table same PR.
- Local skill ported from sister repo: `ideas-intake` (`.agents/skills/ideas-intake/`) ported 2026-12-25 from `Freddo-Espresso-Buddy/freb-workspace-orchestrator` PR #108 (merge `adc7970263e8a9b5fccd41044b4163ff7402b877`); mechanics verbatim, adapt examples/evals to this brain, own locally thereafter.
- `productivity-LICENSE` resolved 2026-12-27: SPDX MIT, Copyright (c) 2026 Matt Pocock; rode in with `grilling`/`grill-me` in `032b3a02b3034ff2c643faf4ad8af2db14d6a991` (initial release) and is byte-identical to upstream `mattpocock/skills` `/LICENSE` (added `2817544484ea89558aabd8a0360e042888fad713`). Filename = upstream category `skills/productivity/`, whose two skills vendored here are `grilling` + `grill-me`. Orphan at skills root removed; identical copies now live in `.agents/skills/grilling/LICENSE` and `.agents/skills/grill-me/LICENSE` (one per owning skill, matching the per-skill license-copy pattern of the other vendored rows). No license text lost.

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
