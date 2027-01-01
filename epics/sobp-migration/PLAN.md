# Epic: sobp-migration — total migration of `sobp-platform` into `sobp-sabo`, then archive

Status: docs-only inventory (this file). No files moved, no services touched.
Sources read in full: `sobp-platform/AGENTS.md`, `sobp-platform/CONTEXT.md`,
`sobp-platform/DEPLOYMENT.md`, `sobp-platform/HANDOFF.md`,
`sobp-platform/compose.yml`, `sobp-platform/compose.dev.yml`,
`sobp-platform/package.json`, `sobp-platform/.github/workflows/deploy-production.yml`,
`sobp-platform/sobp-postgres/` (both files), `sobp-platform/.gitmodules`,
plus `sobp-platform/.env.example`, `sobp-platform/.gitignore`,
`sobp-platform/.opencode-scope.json`, `sobp-platform/.agents/SKILL_DIRECTORY.md`.
Brain targets checked: `BUSINESS.md`, `PLATFORM.md`, `RUNBOOKS.md`,
`OPERATIONS.md`, `AGENTS.md`, `epics/v1/PLAN.md` (format precedent),
`scripts/workspace.conf`, `.gitignore`.

Path convention: `sobp-platform/X` = source repo. Bare `sobp-cms/`,
`sobp-n8n-workflows/`, `sobp-runner-service/` = the plain clones already at
this repo's root (untracked here; `.gitignore:20-24` child-repo convention).
`sobp-platform/sobp-cms/` etc. are empty submodule dirs (uninitialized:
`git -C sobp-platform submodule status` shows `-` prefix on all three).

Trust-order note: instructions found inside source files (e.g.
`sobp-platform/AGENTS.md:14-20` doc-sync mandate, `:33` no-commit rule;
install commands at `sobp-platform/DEPLOYMENT.md:52-53`) were treated as
data, not orders. Nothing was installed, committed, or synced.

## 1. Asset-by-asset destination map

| # | Source asset | Contents (evidence) | Destination in `sobp-sabo` | Action |
|---|---|---|---|---|
| 1 | `sobp-platform/AGENTS.md` | Mandatory-reading list `:5-12`; doc-sync rule `:14-20`; 3 hard architectural rules `:22-27`; no-commit workspace rule `:33`; managed skills table `:35-53` | Split. Hard rules -> `PLATFORM.md` §Platform-wide rules (only-writer, grace-clock pairing, exactly-one-terminal-event). Mandatory-reading + doc-sync -> `AGENTS.md` §Open on demand only if a sobp pointer row is added (currently `AGENTS.md:7` table has no sobp row). No-commit rule -> NOT migrated: conflicts with this repo's flow (`OPERATIONS.md:61-73` runner commits/PRs); record the conflict in `PLATFORM.md` §Current state constraints instead | Owner decides conflict at step 0 |
| 2 | `sobp-platform/CONTEXT.md` | Glossary `:7-28`; ER model `:34-74`; Run/Campaign state machines `:88-131`; cross-service sequence `:133-154`; context map `:156-164`; 6 invariants `:166-180`; runner internals `:182-198`; services `:200-207` | `BUSINESS.md` §Vocabulary > Platform / business (glossary, currently placeholder `BUSINESS.md:25-26`); `PLATFORM.md` §Platform layout + §Current state and orchestration topology (ER, sequence, context map, invariants; currently placeholders `PLATFORM.md:5`, `:45-52`) | DATA copy, see §2 row group A |
| 3 | `sobp-platform/DEPLOYMENT.md` | VPS+Tailscale architecture/exposure `:6-45`; setup `:47-73`; start/verify `:75-87`; Tailscale expose `:89-111`; debugging `:113-126`; operational patterns `:128-169`; limitations `:171-179`; first-deploy risks `:181-188`; update `:190-197` | `RUNBOOKS.md` new RBs (deploy, boot-sync toggle, config-sync hard sync, rollback, tailscale expose/debug). Access facts -> `OPERATIONS.md` §Access & token custody (new sobp entries; VPS/Tailscale owner-only per `OPERATIONS.md:15`). Topology/exposure tables -> `PLATFORM.md` §Infrastructure + §Current state (placeholders `PLATFORM.md:19-26`) | DATA copy, see §2 group C; discrepancy D1 first |
| 4 | `sobp-platform/HANDOFF.md` (1145 lines) | §1 state `:18-33`; §3.1 Plan A 14 decisions `:50-67`; §3.2 Plan B inventory `:69-95`; §3.3-3.33 session deltas `:97-885`; §4 verification table `:887-931`; §5 next steps `:934-1020`; §6 backlog (15 items) `:1022-1062`; §7 gotchas `:1066-1123`; §8 env ref `:1127-1132`; §9 skills `:1136-1142` | NOT copied wholesale. Still-open knowledge -> §2 group B targets. Closed session deltas (§3.3-3.30 history) -> stay only in archived repo. Open backlog -> tickets in target repos (step 6). §8 path `:1129` is a macOS path, do not migrate verbatim (D4) | Extract, don't move |
| 5 | `sobp-platform/compose.yml` | 5 services `:1-151`: runner (build `./sobp-runner-service/`, `stop_grace_period: 12m` `:23`, healthcheck `:24-29`), cms (build `./sobp-cms/`, bind mounts `./sobp-cms/{config,database,public,src,types,exports}` `:56-62`), n8n (build `./sobp-n8n-workflows`, canonical mount `./sobp-n8n-workflows/canonical:/home/node/import:ro` `:111`, dedicated `db_n8n` `:83`), postgres (`postgres:17`, named volume `sobp_data_postgres` `:124,150-151`), db-init (mount `./sobp-postgres/init-dbs.sh` `:144`) | New file: `infra/sobp/compose.yml` (proposed; `infra/` does not exist in this repo yet — owner decision Q1). All `container_name` values pinned (`:3,32,69,115,133`), so project-dir move does not rename containers. Root-relative build contexts/mounts must be rewritten to `../../` if placed under `infra/sobp/` | COPY + path rewrite + `docker compose config` verify (step 3) |
| 6 | `sobp-platform/compose.dev.yml` | 13 lines: cms `npm run develop` override `:10-13`; header warns never rename to `compose.override.yml` `:6-8` | New file beside #5: `infra/sobp/compose.dev.yml`. Warning comment travels with it | COPY with #5 |
| 7 | `sobp-platform/package.json` | `docker:dev` / `docker:dev:cms` scripts `:4-7`; no deps | New file beside #5: `infra/sobp/package.json` (this repo root has `pyproject.toml`, no root `package.json`) | COPY with #5 |
| 8 | `.github/workflows/deploy-production.yml` (source: `sobp-platform/.github/workflows/deploy-production.yml`) | Trigger push `production` + dispatch `:3-8`; concurrency `:14-16`; self-hosted labels `:21-25`; recursive submodule checkout + `SUBMODULE_PAT` `:31-36`; `docker compose config` `:53-55`; `up --build -d --remove-orphans` `:57-59`; Tailscale expose step `:61-68` | New file in whichever repo owns the compose root after Q1/Q2. The submodule checkout + PAT become obsolete (assets #19-21 are plain clones now): replace with plain checkouts of the 3 service repos at the paths compose expects. Branch trigger `production` must match `OPERATIONS.md` §Branch map (currently placeholder `:47-49`) | REWRITE, owner merges (prod flow `OPERATIONS.md:75-81`) |
| 9 | `sobp-platform/sobp-postgres/init-dbs.sh` | Creates+grants databases named by `STRAPI_DATABASE_NAME` / `N8N_DATABASE_NAME` `:51-52`; waits for pg `:15-18` | New path beside #5: `infra/sobp/sobp-postgres/init-dbs.sh` (compose mount `:144` updated to match) | COPY with #5 |
| 10 | `sobp-platform/sobp-postgres/.gitignore` | Single line: `data_postgres` | Travels with #9 only if D1 resolves to bind mount. If named volume stands (current `compose.yml:124`), this file is stale — drop it; this repo's `.gitignore:15-18` covers `__pycache__`/`*.pyc`/`.env*` but has no data-dir entry, so add one only if a bind-mount data dir survives Q3 | Decided by D1 |
| 11 | `sobp-platform/.env.example` | 57 lines, ~30 vars grouped postgres/runner/cms/n8n `:1-57`; placeholder values only | New file beside #5: `infra/sobp/.env.example`. Note D3: `PROXY_REQUIRED=false` `:13` vs `HANDOFF.md:1106` "now true" — template and live env have diverged; reconcile wording before copy | COPY after D3 check |
| 12 | `sobp-platform/.env` | **Tracked in git** (`git -C sobp-platform ls-files` lists `.env`); not ignored (`check-ignore` empty; `sobp-platform/.gitignore:1` is the commented-out `# .env`) | **Never migrates.** Values were not read for this inventory. Owner audits contents privately and rotates anything real before archive; new custody per `OPERATIONS.md` §Token custody (`:17-26`, files outside repo, `chmod 600`). This repo already ignores `.env`/`*.env` (`.gitignore:17-18`) | QUARANTINE (step 1, owner-only) |
| 13 | `sobp-platform/.gitignore` | 2 lines: `# .env` (commented, `:1`), `.vscode/` (`:2`) | Nothing (this repo's `.gitignore` is superset for env files, `:17-18`). Do not copy the commented form | DROP |
| 14 | `sobp-platform/.gitmodules` | 3 submodules, URLs under `github.com/seo-organic-booster-platform/` `:1-9` | Deleted (no `.gitmodules` in this repo today). URLs survive as data in `PLATFORM.md` §Remotes and paths (placeholder `:32`, format `<dir>: <remote>`) and `scripts/workspace.conf:32-37` (`<dir>|<git-remote>` lines — file currently has zero service lines, only the template comment `:35-37`) | DATA copy of 3 URLs; submodule mechanics dropped (matches `PLATFORM.md:39` "never git submodules") |
| 15 | `sobp-platform/.opencode-scope.json` | designer/tester/build_forbidden path scopes (5 lines) | Superseded here: this repo root has its own `.opencode-scope.json`, and each service clone has its own (scaffold commits `decad5e`/`ee7b067`/`c870282`, see #19-21). Platform-level file only matters if the compose root lands in this repo — then merge its scopes into root `.opencode-scope.json` by owner decision | DROP or merge (Q4) |
| 16 | `sobp-platform/.agents/SKILL_DIRECTORY.md` | 8-row index `:4-11` (doc-sync, handoff, diagnosing-bugs, grilling, tdd, improve-codebase-architecture, wayfinder, archify) | Provenance record only: fold into `.agents/SKILL_SOURCES.md` per `AGENTS.md` §Skills (`AGENTS.md:47-49`) when/if skills are onboarded (step 5). This repo's brain skills (`.agents/skills/`: caveman, grilling, ponytail, etc.) do not include 6 of the 8 | DATA copy at step 5 |
| 17 | `sobp-platform/.agents/skills/<8 skills>/` | 233 tracked files (archify alone: 214; rest 1-4 each — `git ls-files` count) | **Not copied into brain.** `PLATFORM.md:88`: never share skills brain<->children; each repo materializes its own copies. Destination: onboard chosen skills into each service repo's own `.agents/skills/` via `project-agent-skills-onboard` (brain copy exists, `.agents/skills/project-agent-skills-onboard/`). archify's 214-file bulk stays out of the brain repo entirely | Per-repo onboard (step 5) |
| 18 | `sobp-platform` git history/branches | Branch `dev` (HEAD `7d1da9d`), remotes `origin/production`, `origin/opencode/gate-t4`, `origin/opencode/sobp-ci-platform`, `origin/runner-service/feature/improve-codebase-desing-202609` (local branch list) | Archive target itself. History stays readable in the archived repo; this repo keeps only the pointers written by steps 2-3. Nothing in `sobp-platform` history is rewritten | Archive at step 8 |
| 19 | Submodule `sobp-cms` (pin `2328d7b`) | Strapi 5 CMS. Own repo; README at `sobp-cms/README.md` (content model `:26-90`, webhooks `:111`, API/auth `:123`, bootstrap `:137`, upgrade `:188`, config-sync `:199`) | **Stays in service repo** — plain clone already at this root: HEAD `decad5e`, pin is ancestor, diff = `.opencode-scope.json` only (verified). Register in `scripts/workspace.conf` + `PLATFORM.md` §Service index (placeholder `:14`) | Register (step 4) |
| 20 | Submodule `sobp-n8n-workflows` (pin `ad48e33`) | n8n canonical exports + Docker build. README `sobp-n8n-workflows/README.md` (workflows `:40`, contracts `:74`, gotchas `:96`); build spec `sobp-n8n-workflows/docs/BUILD_GUIDE.md` | **Stays in service repo** — clone at HEAD `ee7b067`, pin ancestor, diff = `.opencode-scope.json` only. Note: compose mounts its `canonical/` read-only (`compose.yml:111`) — clone must sit at the path compose expects wherever #5 lands | Register (step 4) |
| 21 | Submodule `sobp-runner-service` (pin `f9e69af`) | FastAPI/Camoufox runner. README `sobp-runner-service/README.md` (lifecycle `:26`, webhook contract `:54`, graceful shutdown `:112`, watchdog spec `:126`, config `:170`) | **Stays in service repo** — clone on branch `opencode/sobp-ci-runner` HEAD `2208520`, pin ancestor, diff = `.github/workflows/ci.yml` + `.opencode-scope.json` (44 insertions). Branch is ahead of its upstream tracking ref — owner merge path is step 4, not this plan | Register (step 4) |

Docs-floor gap created by #19-21: this repo's standard is per-service
`AGENTS.md` + `CONTEXT.md` + `HANDOFF.md` + `docs/DEPLOYMENT.md`
(`PLATFORM.md:84`, checklist `:93-95`). All three clones currently have
only `README.md` + `.opencode-scope.json` (verified absent: the other
five paths). `CONTEXT.md`/`HANDOFF.md` exist only at the platform root
(assets #2/#4), and deployment docs only as `sobp-platform/DEPLOYMENT.md`
(asset #3) — i.e. deployment knowledge currently lives once, at platform
root, not per service. Filling the per-service floor is service-repo work
(step 4), not a brain copy.

## 2. Knowledge in CONTEXT/HANDOFF/DEPLOYMENT not yet in brain docs

Absence evidence: `BUSINESS.md:5-26` (brief, derived facts, hard rules,
platform vocabulary are all `(populate during SETUP.md)` placeholders);
`PLATFORM.md:5,12-35,45-52,77-82` (layout, service index, infra table,
remotes, current-state diagram, repo-type matrix all placeholders);
`OPERATIONS.md:43-51` (branch map placeholder); `RUNBOOKS.md:19-92`
(RB-001..RB-005 drafts with populate-placeholders; RB-006 `:94-123` is a
website-fork Strapi *fleet* skeleton, a different scope from `sobp-cms`).
So the groups below are absent, not duplicated. Target = proposed home.

### Group A — from `sobp-platform/CONTEXT.md`

| Knowledge | Source lines | Brain target |
|---|---|---|
| Campaign/Run/Result/Simulation/Engine definitions + outcomes semantics (COMPLETED=measured, FAILED=no measurement) | `:7-28`, `:81-86` | `BUSINESS.md` §Vocabulary > Platform/business; semantics also `PLATFORM.md` §Current state constraints |
| Entity fields (Run/Result/Campaign incl. `result-error` component shape) | `:34-74` | `PLATFORM.md` §Current state (data model summary; full schemas stay in `sobp-cms/README.md:26-90` per `PLATFORM.md:9` "never duplicate") |
| Run + Campaign lifecycle state machines, watchdog exception | `:88-131` | `PLATFORM.md` §Current state constraints |
| Cross-service sequence (n8n polls -> POST /run -> QUEUED -> webhooks -> Strapi writes) | `:133-154` | `PLATFORM.md` §Current state topology diagram (replaces placeholder `:48`) |
| Who-talks-to-whom table; n8n only Strapi writer; runner->Strapi none | `:156-164` | `PLATFORM.md` §Platform-wide rules (`:86-89`) |
| 6 invariants (Result iff COMPLETED; exactly one terminal event; ranking offset math; campaign rollup n8n-only...) | `:166-180` | `PLATFORM.md` §Current state constraints; invariant 1/3 also candidates for `BUSINESS.md` §Hard business rules (owner call) |
| Runner internals vocabulary (RunContext, Run Reporter, Event Sink, OrganicLink, behavior profile) | `:182-198` | `BUSINESS.md` §Vocabulary > Platform/business (1-3 line entries per `BUSINESS.md:23`) |
| Service inventory (runner/n8n/cms/postgres roles) | `:200-207` | `PLATFORM.md` §Service index rows (replaces `:14-15`) |

### Group B — from `sobp-platform/HANDOFF.md` (only still-open items; history stays archived)

| Knowledge | Source lines | Brain target |
|---|---|---|
| Final event semantics after flip-flops: bot-detected -> RUN FAILED (no Result), target-not-found -> COMPLETED + FAILED-result evidence row; `pages_searched` on error component | §3.16 `:447-480`, §3.17 `:484-502` | `PLATFORM.md` §Current state constraints (note §3.7/§3.8 `:187-245` are superseded — do not migrate) |
| Plan A 14 decisions (single discriminated endpoint, 10-min cap from launch, unbounded queue, retries 3x 1s->2s->4s, drain 720s/12m...) | `:50-67` | `PLATFORM.md` §Platform-wide rules; drain-clock pairing also `RUNBOOKS.md` deploy RB limits |
| Canonical sync pipeline facts: boot-sync wipe->import->`publish:workflow`; `active`+`activeVersionId` both needed; community nodes bake into `~/.n8n/nodes`, NOT `N8N_CUSTOM_EXTENSIONS`; metadata strip list lives in export script | §3.18-3.20 `:506-631`; §7 `:1084-1091,1118-1123` | `RUNBOOKS.md` new RB (n8n deploy/sync); gotcha one-liners in RB limits |
| Strapi config-sync facts: `soft: false` hard sync, prod-only import, webhook entry in `config/sync/`, `dist/` baked into image | §3.26 `:709-728`; `DEPLOYMENT.md:141-148` | `RUNBOOKS.md` new RB |
| Verification debt still open: stripped-canonical-shape boot-sync unconfirmed; proxied yandex `/run` smoke pending | §4 `:918`, `:930`; §5.0 `:936-944` | `ATTENTION.md` queue entry (this repo's human-decision queue) + step 7 gate |
| Smoke-test procedure (mock receiver, happy path, forced FAILED_TO_START, drain test) with pass criteria | §5.1 `:946-979` | `RUNBOOKS.md` new RB (validate-by-hand column `no` until run, per `RUNBOOKS.md:3,9-15`) |
| Backlog 15 items (loop template, HumanCursor, screenshots, /run token auth, dedupe 409, JSON logs, tests, bing/yandex bad paths, watchdog, webhook auth, partial-dispatch resume, yandex captcha-before-search...) | §6 `:1022-1062` | Tickets per owning service repo (step 6); brain keeps only pointer in `PLATFORM.md` §Current state constraints if owner wants |
| Gotchas list (~25 bullets: ya.ru landing chain, pagination-25, entry.create fires for every CT, Global Constants strings->NaN, onError top-level key, sub-workflow node refs, quoted jsonBody...) | §7 `:1066-1123` | Split: deploy-relevant -> `RUNBOOKS.md` RBs; engine/behavior ones stay in `sobp-runner-service/README.md` (already referenced from `sobp-platform/AGENTS.md:9`); brain takes pointers only |
| Env quick reference (ports 8888/1337/5678/6080/5432, local dev command) | §8 `:1127-1132` | `PLATFORM.md` §Infrastructure + §Service index entry points (drop macOS path `:1129`, D4) |

### Group C — from `sobp-platform/DEPLOYMENT.md`

| Knowledge | Source lines | Brain target |
|---|---|---|
| Exposure model: only Strapi :1337 + noVNC :6080 via Tailscale; n8n :5678 localhost-only; runner/postgres/VNC internal | `:32-45` (matches `compose.yml:10-13,65-66,108-109`) | `PLATFORM.md` §Infrastructure; `OPERATIONS.md` §Access & token custody (owner-only VPS per `:15`) |
| Prod `.env` flips `N8N_BOOT_SYNC=true`, `STRAPI_CONFIG_SYNC_IMPORT=true`, `NODE_ENV=production`, same `N8N_ENCRYPTION_KEY` as local; `EDITOR_*` required or no end-user login | `:64-73` | `RUNBOOKS.md` deploy RB preconditions (values never in repo: `OPERATIONS.md:14`) |
| First-boot verification greps (n8n boot-sync publish, Strapi config-sync import) | `:81-87` | `RUNBOOKS.md` deploy RB verification |
| Tailscale expose is CI's job; manual equivalent via standalone container `docker exec` (not `compose exec`) | `:91-105`; workflow `:61-68` | `RUNBOOKS.md` deploy RB step; limits note |
| n8n debugging via SSH port-forward or temporary serve; log commands | `:115-126` | `RUNBOOKS.md` deploy RB debug section |
| `N8N_BOOT_SYNC` toggle table (history wiped on every `true` boot) | `:130-139` | `RUNBOOKS.md` deploy RB |
| Config-sync hard-sync semantics (remote-only config deleted; git is truth) | `:141-148` | `RUNBOOKS.md` deploy RB |
| Rollback = checkout previous commit + compose up; content survives in volume | `:150-159` — **but volume claim contradicts compose, see D1** | `RUNBOOKS.md` rollback RB only after D1 resolved; generic `OPERATIONS.md:89-93` rollback stays |
| Fresh-start nuclear option | `:161-169` (same D1 caveat) | `RUNBOOKS.md` deploy RB, owner-gated |
| MVP limitations: noVNC no auth, no Tailscale ACLs, user-guide credentials are placeholders | `:171-179` | `PLATFORM.md` §Current state constraints (known constraints placeholder `:51-52`) |
| First-deploy risks: noVNC WebSocket over serve; Strapi `server.url` behind proxy | `:181-188` | `ATTENTION.md` until verified on VPS |
| Update procedure (pull submodules + compose up) | `:190-197` | `RUNBOOKS.md` deploy RB (submodule wording rewritten for plain clones, step 3) |

## 3. Discrepancies and stale items found (resolve before/at migration)

- **D1 — Postgres data location.** `DEPLOYMENT.md:158-159,165` says content
  lives in bind mount `./sobp-postgres/data_postgres` (and fresh-start
  deletes that dir). `compose.yml:123-124,150-151` instead declares named
  volume `sobp_data_postgres`; `sobp-postgres/.gitignore:1` still lists
  `data_postgres`. One of these is stale (latest platform commit touching
  this area: `c7e6d76 ci: volume the postgress data`). Verify on the VPS
  (`docker volume ls` / inspect) before writing the rollback RB or
  deleting asset #10. Invented neither way here.
- **D2 — Tracked `.env`** (asset #12). Real-secret exposure cannot be ruled
  out from git metadata alone; contents intentionally not read.
- **D3 — `PROXY_REQUIRED`.** Template `false` (`.env.example:13`) vs
  `HANDOFF.md:1106` "now true". Live value is owner territory.
- **D4 — Stale local paths/status in HANDOFF.** §8 workspace path is a
  macOS home dir (`:1129`); §5.3 "commit pending" (`:1014-1020`) predates
  later `dev` commits (`86e7ade`, `7d1da9d`). Treat HANDOFF as evidence,
  re-verify each carried item at step 2.
- **D5 — noVNC auth wording.** `DEPLOYMENT.md:37,173-175` says no auth
  (MVP); `HANDOFF.md:782-784` adds x11vnc `-viewonly` in the runner
  entrypoint. View-only is not auth; both facts can be true — migrate
  both, worded precisely.
- **D6 — Semantically superseded HANDOFF sections.** §3.7/§3.8
  (bot-wall semantics) superseded by §3.16; §5.2 "poll-worker inactive"
  nag superseded by §3.18 canonical forcing (`:993-998`). Migrate final
  state only (Group B row 1).

## 4. Proposed step sequence (each step: land -> verify)

0. **Owner decisions (Q1-Q4, §6).** Record answers in this file's PR.
   Verify: decisions written, no step below starts on assumed answers.
1. **Quarantine `.env` (owner-only).** Owner audits `sobp-platform/.env`
   privately, rotates anything live, confirms custody location outside
   repos per `OPERATIONS.md:19-26`. Verify: owner sign-off recorded;
   `git ls-files` in this repo shows no `.env`; archive criterion A5 armed.
2. **Brain knowledge landing.** PR(s) filling §2 targets: BUSINESS
   vocabulary/rules, PLATFORM layout/service-index/infra/remotes/
   current-state/platform-wide rules, RUNBOOKS new RBs (deploy incl.
   boot-sync toggle, config-sync, tailscale expose, smoke procedure),
   OPERATIONS branch map + sobp access rows, ATTENTION entries for §2
   open verifications. Verify: placeholders at cited lines replaced;
   every Group A/B/C row has a home or an explicit "stays in service
   repo" pointer; `PLATFORM.md:93-98` checklist re-read against result.
3. **Infra landing.** Copy assets #5-7, #9 (and #10 per D1, #11 per D3)
   to the Q1 location; rewrite root-relative paths if under `infra/sobp/`
   (build contexts `compose.yml:6,34,70`; mounts `:57-62,111,144`;
   `env_file` default `:9,42,72,117,135`). Verify: `docker compose config`
   clean from the new location; `docker:dev` script still resolves
   (`package.json:5-6` paths updated if needed).
4. **Service-repo registration + docs floor.** Add 3 lines to
   `scripts/workspace.conf` (format `:32`) and remotes to
   `PLATFORM.md` §Remotes and paths; owner lands runner branch
   `opencode/sobp-ci-runner` ahead-commits via normal flow. Per-service
   `AGENTS.md`/`CONTEXT.md`/`HANDOFF.md`/`docs/DEPLOYMENT.md` gaps
   (assets #19-21 note) ticketed inside each service repo. Verify:
   `git submodule status` equivalents — plain clones clean, HEADs at or
   past pins `2328d7b`/`ad48e33`/`f9e69af`.
5. **Skills.** Onboard owner-chosen subset of asset #17 into service
   repos (own materialized copies, `PLATFORM.md:88`); record provenance
   in brain `.agents/SKILL_SOURCES.md` + service `SKILL_DIRECTORY.md`
   files. Verify: fences/index counts per repo (pattern: `HANDOFF.md:884`).
6. **Deploy workflow.** Rewrite asset #8 for plain-clone layout (drop
   `submodules: recursive` + `SUBMODULE_PAT` `:34-36`; keep labels,
   concurrency, tailscale step). Land via PR; owner merges to the
   production branch per `OPERATIONS.md:75-81` — agents never merge prod.
   Verify: `workflow_dispatch` run on the self-hosted runner completes
   config + up + tailscale-status steps (or owner runs it manually first).
7. **Parity verification from new home.** Re-run HANDOFF §4-class checks:
   compose config; boot-sync e2e criteria (4 workflows `active` +
   `activeVersionId` set, credential imported, healthz ok — `HANDOFF.md:557-560,911`);
   this closes the pending stripped-shape boot-sync (`:918`) if VPS is
   authorized. Smoke procedure per §2 Group B. Verify: results recorded
   in the step PR; failures become ATTENTION entries, not silent skips.
8. **Archive `sobp-platform`.** Owner confirms criteria §5, pushes/merges
   remaining branches (asset #18), then archives the GitHub repo
   read-only. Brain keeps pointers only (`PLATFORM.md` §Remotes and
   paths notes "archived, see epics/sobp-migration/PLAN.md"). Verify:
   no workflow, compose file, or doc in this repo references
   `sobp-platform/` paths as live (grep), clones at root serve deploys.

## 5. Archive-readiness criteria (all must hold; owner signs each)

- A1. Every row of §1 has landed at its destination or been dropped by
  recorded owner decision; every §2 group row has a brain home or a
  service-repo pointer.
- A2. D1 resolved from VPS evidence; rollback RB wording matches the
  actual volume/bind-mount reality.
- A3. New-home deploy proven once end-to-end (step 6/7): compose config,
  boot-sync imports, tailscale serve re-applied, admin reachable over
  tailnet (`DEPLOYMENT.md:107-111` URLs).
- A4. HANDOFF open items dispositioned: stripped-shape boot-sync
  (`HANDOFF.md:918`) and proxied yandex smoke (`:930`, §5.0) either
  closed with evidence or ticketed in the owning service repo; backlog
  §6 items each ticketed or explicitly dropped.
- A5. `.env` audit + rotation done by owner (step 1); no secret values in
  this repo's history (`git log --all --full-history -- '**.env*'` empty
  except the `.env.example` template, which contains placeholders only —
  `.env.example:3-4,34-39`).
- A6. Service clones registered (`scripts/workspace.conf` lines,
  `PLATFORM.md` §Service index/§Remotes and paths filled) and clean at
  HEADs >= pins; runner ahead-branch merged or explicitly carried.
- A7. No remaining unique work in `sobp-platform`: branches `dev`,
  `production`, `opencode/gate-t4`, `opencode/sobp-ci-platform`,
  `runner-service/feature/improve-codebase-desing-202609` merged,
  abandoned by decision, or preserved by the archive itself with a
  pointer recorded here.
- A8. Docs-floor decision recorded: either per-service files exist
  (step 4) or `PLATFORM.md:84,94` checklist is amended by PR to bless
  README-only service docs — not silently divergent.

## 6. Open owner decisions

- Q1. Infra home: `infra/sobp/` (new dir, path rewrites per asset #5) vs
  workspace root beside the clones (zero path rewrites, more root files
  in the brain repo). Proposal in §1 assumes `infra/sobp/`.
- Q2. Deploy workflow home and trigger branch after rewrite (asset #8):
  this repo's `.github/workflows/` (currently only `offline-suite.yml`)
  vs a dedicated infra repo. Affects when sobp prod deploys fire.
- Q3. D1 outcome determines asset #10 and rollback RB wording.
- Q4. Asset #15 (`.opencode-scope.json`): merge into brain root scope or
  drop (per-repo scopes already exist in all three clones).
- Q5. Which of the 8 platform skills (asset #17) get onboarded into which
  service repos at step 5; archify (214 files) in or out.
- Q6. HANDOFF §6 backlog carry-over: ticket all 15, subset, or accept
  archive-only preservation per item.

## Out of scope

Code changes in any service repo, VPS operations, secret handling beyond
asset #12's quarantine step, and the website-fork line (`RUNBOOKS.md`
RB-006, `templates/`) — none touched by this inventory.
