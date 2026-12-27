# SKILL_SOURCES.md - Vendored skill provenance

Every skill under `.agents/skills/` has a row here: upstream repo + pulled commit + verified license, or explicit `local`/`unverified` with evidence stem. Never invent upstream/commit/license. Verified 2026-12-16; re-verified 2026-12-27 (productize S2: rows completed for every skill dir; checks = SKILL.md frontmatter, LICENSE files in dir, this repo `git log --diff-filter=A/--follow` per dir, `.agents/SKILL_DIRECTORY.md` + `~/.agents/SKILL_DIRECTORY.md` locators (home tree is not a git repo), upstream clones blob-compared where reachable); re-verified 2026-12-27 (productize S12: upstream HEADs resolved via `git ls-remote`/shallow clones, per-skill diffs recorded before applying, licenses re-read at HEAD).

| Skill | Local path | Upstream URL | Upstream path | Pulled commit | License (verified) | Adaptation |
|---|---|---|---|---|---|---|
| frontend-design | `.agents/skills/frontend-design` | https://github.com/anthropics/skills | `skills/frontend-design/` | `719bc4d770751e89b8937629f83a2f87bcdef070` | Apache-2.0 (`LICENSE.txt` in skill dir; re-verified at HEAD 2026-12-27) | Vendored as-is (`SKILL.md` + `LICENSE.txt`); blob-identical at HEAD (checked 2026-12-27, S12) |
| webapp-testing | `.agents/skills/webapp-testing` | https://github.com/anthropics/skills | `skills/webapp-testing/` | `c82f95bc9d46711013adb11f692bcd915f559ce0` (checked HEAD `719bc4d770751e89b8937629f83a2f87bcdef070` 2026-12-27, S12; narrowed adaptation retained) | Apache-2.0 (`LICENSE.txt` in skill dir; re-verified at HEAD 2026-12-27) | Narrow Playwright e2e, tester lane; keep `scripts/with_server.py` (identical at HEAD), license; no examples vendored (upstream examples at HEAD not taken); generic upstream SKILL.md content beyond narrowed scope not re-added |
| qa-only | `.agents/skills/qa-only` | https://github.com/garrytan/gstack | `qa-only/` | `0018547dc8ae41c72dc3097e510484362f064f0d` (checked HEAD `e5d29ccd21d36e8a71e18755bb15015ebf4d8794` 2026-12-27, S12: upstream `qa-only/` removed/cut, no path at HEAD; local adapted retained) | MIT (`/LICENSE`, Copyright (c) 2026 Garry Tan; copy in skill dir; root LICENSE at HEAD re-verified 2026-12-27, hash unchanged) | Adapted: remove gstack runtime preamble/helper binaries; keep report-only doctrine, evidence rules, probe flow, self-contained; S12: nothing applied (upstream path gone) |
| i18n-localization | `.agents/skills/i18n-localization` | https://github.com/alirezarezvani/claude-skills | `engineering/skills/i18n-localization/` | `40b19f35dbeb989f87fae219f700cbc7af635a61` (= HEAD, checked 2026-12-27, S12) | MIT (`/LICENSE`, Copyright (c) 2025 Alireza Rezvani; copy in skill dir; re-verified at HEAD 2026-12-27) | Vendored as-is (`SKILL.md`, assets, references, scripts, license); HEAD unchanged since pull; two local script cleanups from `d70ecc2` retained (with-open write in `hardcoded_strings.py` self-test; simplified always-False fuzzy flag in `locale_sync.py`) — reverting to same-commit upstream would lose them for no upstream gain |
| caveman | `.agents/skills/caveman` | https://github.com/JuliusBrussee/caveman | `skills/caveman/` | `95227c7c981aa64e97c2398cb3d704e2612fe4b7` | Apache-2.0 (upstream `LICENSING.md`/`LICENSE` at HEAD, re-verified 2026-12-27; pre-3.0.0 MIT parts retained under `LICENSE-MIT`; no license copy vendored locally) | Vendored as-is at `95227c7` (`SKILL.md` + `README.md` verbatim from upstream HEAD, S12 2026-12-27); supersedes S2 unverified/adapted-at-import record (alias sentence restored from upstream; was imported in `032b3a02b3034ff2c643faf4ad8af2db14d6a991`) |
| grill-me | `.agents/skills/grill-me` | https://github.com/mattpocock/skills | `skills/productivity/grill-me/` | `688f28b1fffc493a91d0d92f4a41ec1a8a853194` | MIT (Copyright (c) 2026 Matt Pocock; copy now in skill dir as `LICENSE`, ex-`productivity-LICENSE`; re-verified at HEAD 2026-12-27) | Vendored as-is (alias invoking `grilling`); blob-identical at HEAD (checked 2026-12-27, S12). Imported in `032b3a0` |
| grilling | `.agents/skills/grilling` | https://github.com/mattpocock/skills | `skills/productivity/grilling/` | `688f28b1fffc493a91d0d92f4a41ec1a8a853194` | MIT (Copyright (c) 2026 Matt Pocock; copy now in skill dir as `LICENSE`, ex-`productivity-LICENSE`; re-verified at HEAD 2026-12-27) | Vendored as-is at `688f28b` (`SKILL.md` + `agents/openai.yaml` verbatim from upstream HEAD, plus `LICENSE` copy per S2 pattern, S12 2026-12-27); supersedes S2 unverified/adapted-at-import record (imported in `032b3a0`) |
| ponytail | `.agents/skills/ponytail` | https://github.com/DietrichGebert/ponytail | `skills/ponytail/` | `c01848810e995f356b91dfcf5d1d24fa8c5dda67` | MIT (frontmatter `license: MIT`; upstream `/LICENSE` Copyright (c) 2026 DietrichGebert, re-verified at HEAD 2026-12-27; no license copy vendored locally) | Vendored as-is; blob-identical at HEAD (checked 2026-12-27, S12). Imported in `032b3a0` |
| ponytail-review | `.agents/skills/ponytail-review` | https://github.com/DietrichGebert/ponytail | `skills/ponytail-review/` | `c01848810e995f356b91dfcf5d1d24fa8c5dda67` | MIT (upstream `/LICENSE` Copyright (c) 2026 DietrichGebert, re-verified at HEAD 2026-12-27; no license copy vendored locally) | Locally adapted (`8e70dad` lineage: `Scope:` lead-in, `Out of scope`/`Regressions` groups, `Scope:` verdict kept); S12 2026-12-27 applied non-conflicting upstream HEAD change only (limits-probing sentence in Bug item); conflicting upstream removals of local adaptations not taken. Imported in `032b3a0` |
| ideas-intake | `.agents/skills/ideas-intake` | https://github.com/Freddo-Espresso-Buddy/freb-workspace-orchestrator | `.agents/skills/ideas-intake/` | `adc7970263e8a9b5fccd41044b4163ff7402b877` (PR #108 merge, per selection note below; local port origin, commit unchanged; checked HEAD `72e8cebdb0b45721e8b23a1ad4fe08ca3ee6cbb7` 2026-12-27 S12 via git clone) | unverified (no upstream LICENSE found: clone at HEAD `72e8ceb` 2026-12-27 has no root `LICENSE`/`COPYING` and no LICENSE in upstream `.agents/skills/ideas-intake/`; no license frontmatter upstream or locally) | Ported 2026-12-25 in `6c2bc7feae52b04e6115a35ccea903501e19e073`; mechanics verbatim, examples/evals adapted; locally owned thereafter (see ADR-013); S12 2026-12-27 checked HEAD `72e8ceb` via git clone: upstream diverged (done-status/categorization changes conflicting with local INDEX rules: implemented-items-never-enter-INDEX, no done status); upstream NOT applied, local divergence RETAINED deliberately per 'locally owned thereafter' |
| check-catalog-review | `.agents/skills/check-catalog-review` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0` (initial release); `local` row in `.agents/SKILL_DIRECTORY.md` |
| continuous-improvement | `.agents/skills/continuous-improvement` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md`; edited locally since (e.g. `4e94fa3`) |
| executor-dispatch | `.agents/skills/executor-dispatch` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-agent-skills-onboard | `.agents/skills/project-agent-skills-onboard` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories (`~/.agents` locator `~/.agents/skills/project-agent-skills-onboard`, content retained here) |
| project-lifecycle | `.agents/skills/project-lifecycle` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `8469e3dc62e16a40b9a275f53ae0f48aa16afd47` (2026-12-16) with ADR-010/011 as stated source; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-skill-picker | `.agents/skills/project-skill-picker` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories |
| task-intake | `.agents/skills/task-intake` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| workspace-setup | `.agents/skills/workspace-setup` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |

## Selection notes

- Repo license now AGPL-3.0-only (`LICENSE`, `DECISIONS/ADR-014-license-agpl-commercial.md`): vendored MIT/Apache-2.0 skills below remain compatible downstream (permissive → AGPL one-way); upstream license notices retained in skill dirs where vendored.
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
