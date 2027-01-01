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
| continuous-improvement | `.agents/skills/continuous-improvement` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md`; edited locally since (e.g. `4e94fa3`) |
| ideas-intake | `.agents/skills/ideas-intake` | local | — | — | local (project AGPL) | Local clean-room rewrite 2026-12-27 (audit-p0 L2) from the behavior of the `adc7970` port (Freddo-Espresso-Buddy/freb-workspace-orchestrator PR #108, ported 2026-12-25 in `6c2bc7f`; no upstream LICENSE found at HEAD `72e8ceb` checked 2026-12-27, so no upstream text retained beyond functional formats); behavior preserved, expression replaced; see ADR-013 addendum 2026-12-27 |
| executor-dispatch | `.agents/skills/executor-dispatch` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-agent-skills-onboard | `.agents/skills/project-agent-skills-onboard` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories (`~/.agents` locator `~/.agents/skills/project-agent-skills-onboard`, content retained here) |
| project-lifecycle | `.agents/skills/project-lifecycle` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `8469e3dc62e16a40b9a275f53ae0f48aa16afd47` (2026-12-16) with ADR-010/011 as stated source; `local` row in `.agents/SKILL_DIRECTORY.md` |
| project-skill-picker | `.agents/skills/project-skill-picker` | local | `—` | `—` | MIT (`SKILL.md` frontmatter `license: MIT`, author manual; no separate LICENSE file) | Local-origin: added in `032b3a0`; `local` in both skill directories |
| task-intake | `.agents/skills/task-intake` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |
| workspace-setup | `.agents/skills/workspace-setup` | local | `—` | `—` | unverified (no per-skill LICENSE/frontmatter license; repo `LICENSE` governs this repo) | Local-origin: added in `032b3a0`; `local` row in `.agents/SKILL_DIRECTORY.md` |

## Selection notes

- Repo license now AGPL-3.0-only (`LICENSE`, `DECISIONS/ADR-014-license-agpl-commercial.md`): vendored MIT/Apache-2.0 skills below remain compatible downstream (permissive → AGPL one-way); upstream license notices are in skill dirs where a license copy is vendored, and in root `NOTICE` attribution for the rest.
- Never vendor license-incompatible skills: verify permissive license at pull time or drop, re-pick. Drop `accessibility-engineering` in selection; not vendored.
- Deferred, not vendored yet:
  - SEO skills: after lifecycle SEO checklist lands.
  - Cloudflare skills: at first fork scaffold.
  - WordPress skills: at first WordPress fork.
- Refresh row: fetch new default-branch HEAD, re-check license, update commit/files, update table same PR.
- `productivity-LICENSE` resolved 2026-12-27: SPDX MIT, Copyright (c) 2026 Matt Pocock; rode in with `grilling`/`grill-me` in `032b3a02b3034ff2c643faf4ad8af2db14d6a991` (initial release) and is byte-identical to upstream `mattpocock/skills` `/LICENSE` (added `2817544484ea89558aabd8a0360e042888fad713`). Filename = upstream category `skills/productivity/`, whose two skills vendored here are `grilling` + `grill-me`. Orphan at skills root removed; identical copies now live in `.agents/skills/grilling/LICENSE` and `.agents/skills/grill-me/LICENSE` (one per owning skill, matching the per-skill license-copy pattern of the other vendored rows). No license text lost.

## Scopes and enablement

Single home scope/enablement state.

Skill groups: setup/onboarding; orchestrator loop (intake, dispatch, continuous improvement); website lifecycle (+ vendored frontend-design, webapp-testing, qa-only, i18n-localization); design interview (grill-me, grilling); simplify/review (ponytail, ponytail-review); compression voice (caveman).

- `platform`: this brain, `.agents/skills/`.
- `child`: each child repo own service-specific skills.
- `user`: home index `~/.agents/SKILL_DIRECTORY.md` (see `.agents/skills/project-skill-picker/SKILL.md`, `.agents/skills/project-agent-skills-onboard/SKILL.md`).
- Default: enable in scope. Opt out only via `disabled:` list here; empty today, none disabled.

## Trigger registry

Match model-side v1: no runtime matcher/loader; model apply table vs each skill frontmatter description.

| Skill | Trigger | Signal |
|---|---|---|
| caveman | keyword | /caveman, "caveman mode", "talk like caveman", "be brief", "less tokens" |
| continuous-improvement | task | the end of a work session, weekly, or on demand |
| executor-dispatch | task | an accepted brief is ready for work |
| frontend-design | task | building new UI or reshaping an existing one |
| grill-me | keyword | A relentless interview to sharpen a plan or design |
| grilling | keyword | the user wants to stress-test their thinking, or uses any 'grill' trigger phrases |
| i18n-localization | task | adding UI text, adding or shipping a language, reviewing translation files, or building i18n into an app |
| ideas-intake | task, path | files appear or change under IDEAS/raw/, when the owner wants IDEAS indexed, refreshed, or otherwise brought up to date, or when they ask what to work on next — backlog picks, roadmap items, next-step suggestions |
| ponytail | task, keyword | any coding task (writing, fixing, refactoring, reviewing, choosing dependencies) and when the user says "ponytail", "be lazy", "simplest solution", "yagni", or complains about over-engineering or bloat |
| ponytail-review | keyword | "review this", "code review", "review the last commit", "review my PR", "is this over-engineered", /ponytail-review |
| project-agent-skills-onboard | task | Materialize chosen skills into a target project: pull remote skills from their index locators at latest default-branch HEAD and copy locally-owned skills into the project .agents root, generate AGENTS.md with a managed skills section, write the project SKILL_DIRECTORY.md and .agents/SKILL_SOURCES.md provenance, scaffold CONTEXT/HANDOFF stubs, then run an inline redundancy cleanup pass |
| project-lifecycle | task | website forks |
| project-skill-picker | task | Pick skills for a new project from the home lite index descriptions, grouped as a flow |
| qa-only | keyword | qa report only or test but do not fix |
| task-intake | task | any trigger arrives (human request, enabled check, CI event, or in-flight follow-up) |
| webapp-testing | task | adding or running e2e coverage for critical journeys forms language switching and SEO assertions |
| workspace-setup | keyword | setting up this workspace for a platform for the first time, adding/removing platform repositories, or reconfiguring harnesses and models |
