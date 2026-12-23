# Super Agent Workspace

A project-agnostic, plug-and-play **multi-repository platform orchestrator workspace**. Run one coordinating agent ("the orchestrator") across all repositories that make up your platform — frontend, backend, mobile, CMS, workers, and infrastructure — backed by a persistent markdown knowledge base ("the brain"), swappable harnesses and models, deterministic shell/Python guardrails, and bundled skills.

---

## Core Architecture

1. **The Brain (Markdown)** — The platform knowledge base (`AGENTS.md`, `INIT.md`, `ORCHESTRATOR.md`, `ROUTING.md`, `AUTONOMY.md`, `CHECKS.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `ARCHITECTURE.md`, `DEPLOY.md`, `ACCESS.md`, `COMMS.md`, `RISK-LOG.md`, `LESSONS.md`, `ATTENTION.md`, `DECISIONS/`, `RUNBOOKS/`). It outlives any individual model or coding harness.
2. **Swappable Seats (Harnesses & Models)** — By default, **dsh** (DeepSeek Harness) runs the orchestrator seat and **opencode** runs isolated per-ticket executor sessions (`build` agent for code edits, read-only `plan` agent for reviews, audits, and decisions). During `SETUP.md`, the agent suggests our default harness and model table (model slugs are not live-probed; treat them as a starting point) and lets you customize any harness, provider, or per-lane model.
3. **Deterministic Guardrails (`scripts/`)** — Shell and Python scripts enforce single-local execution locks, per-repo review-first queues, pre-dispatch validation (`dispatch-guard.sh`), orchestrator action classification (`orchestrator-governor.sh`), cross-family reviewer diversity and table/lane parity (`check-model-routing.sh`), secret scanning (`check-brief-secrets.sh`), fail-closed PR provenance with per-role path scope (`pr-create.sh`, `pr-merge.sh`, `check-pr-provenance.sh`, `role-scope.sh`), and release gates (`release-guard.sh`).
4. **Zero Worktrees, Main-Checkout Queued Execution** — Every associated platform repository lives as a plain git clone inside the workspace root (ignored by the workspace's `.gitignore`). Executors attach branch `opencode/<ticket>` directly in each repo's main checkout, serialized per repo via `scripts/repo-queue.sh`.

---

## Plug-and-Play Quickstart

### 1. Clone this workspace & move your platform repos inside

```sh
git clone https://github.com/spiros3p/super-agent-brain.git my-platform-workspace
cd my-platform-workspace

# Move your existing platform repositories into this workspace directory
# (or prepare their git remote URLs so setup can clone them for you):
mv /path/to/your-web-app ./
mv /path/to/your-api-service ./
mv /path/to/your-worker-service ./
```

### 2. Run interactive User–Agent Setup

Start your coding agent (`dsh`, `opencode`, Claude Code, or Cursor) at the workspace root and prompt:

> **`Read SETUP.md and run /workspace-setup with me.`**

During setup, the agent will:
- **Auto-discover your moved platform repositories**, inspect their git remotes, default/production branches, tech stacks, and CI workflows, and wire up `scripts/workspace.conf`, `.gitignore`, `SERVICES.md`, `PLATFORM.md`, `DEPLOY.md`, and `ARCHITECTURE.md`.
- **Prompt you with harness and model recommendations** (using our `dsh` + `opencode` default routing table below as the default) and configure `ROUTING.md`, `dsh/models/`, and `opencode/models/` to match your choices.
- **Capture your platform mission and hard business invariants** in `BUSINESS.md` and `GLOSSARY.md`.
- **Configure your autonomy level** (`L1` propose-only or `L2-dev` autonomous dev deploys) and **21-check catalog** (`CHECKS.md`, all disabled by default).
- **Onboard per-repo skills** into your child repositories using the bundled `project-skill-picker` and `project-agent-skills-onboard` skills.

### 3. Execute First Boot

Once setup commits your tailored brain, run the preflight boot sequence:

> **`Read FIRST_BOOT.md and execute it. Go.`**

Or launch the orchestrator directly via the helper script:

```sh
./scripts/dsh-orchestrator.sh
```

---

## Default Harnesses & Model Routing (Customizable in `SETUP.md`)

During `SETUP.md`, the setup agent proposes this default configuration. You can accept it with `yes` or define your own harnesses, providers, and models per lane:

| Lane / Role | Default Harness & Agent | Default Model | Fallback 1 | Fallback 2 / terminal |
|---|---|---|---|---|
| **Orchestrator loop** | `dsh` (main session) | `opencode-go/deepseek-v4.1-flash` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) | queue |
| **Hard planning (`planning`)** | `opencode` (`plan` read-only) | `opencode-go/kimi-k3.2-flash` (max) | `nvidia/moonshotai/kimi-k3.1-pro` (high) | queue |
| **Structured decisions (`decisions`)** | `opencode` (`plan` read-only) | `opencode-go/kimi-k3.2-flash` (max) | `nvidia/minimaxai/minimax-m3.1-flash` (thinking) | queue |
| **Audits (`audits`)** | `opencode` (`plan` read-only) | `opencode-go/muse-ember-1.1` (high) | `nvidia/moonshotai/kimi-k3.1-pro` (high) | queue |
| **Build (`build`)** | `opencode` (`build` agent) | `opencode-go/muse-ember-1.1` (high) | `nvidia/stepfun-ai/step-5-preview` (high) | queue |
| **Designer (`designer`)** | `opencode` (`build` agent, local-only) | `opencode-go/deepseek-v4.1-flash` (high) | `nvidia/z-ai/glm-5.3-flash` (high) | queue |
| **Tester (`tester`)** | `opencode` (`build` agent, local-only) | `opencode-go/muse-ember-1.1` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (thinking) | queue |
| **Architect (`architect`)** | `opencode` (`build` agent, reason-gated) | `opencode-go/kimi-k3.2-flash` (max) | `nvidia/moonshotai/kimi-k3.1-pro` (high) | queue |
| **Review (`review`)** | `opencode` (`plan` read-only) | `opencode-go/glm-5.3-flash` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (thinking) | queue |
| **SEO / Growth (`seo`)** | `opencode` (`build` agent) | `opencode-go/deepseek-v4.1-flash` (high) | `nvidia/moonshotai/kimi-k3.1-pro` (high) | queue |
| **Smoke (`smoke`)** | `opencode` (`plan` read-only) | `opencode/deepseek-v4.1-flash-free` (high) | — | — |

- **Cross-family reviewer rule (`ADR-005`)**: The `review` lane must use a different model family than the `build` lane and runs under the read-only `plan` agent (edit and bash denied). Validated by `scripts/check-model-routing.sh`.
- **Flagship discipline (`ADR-003`)**: The `architect` lane always requires `--architect-reason/--flagship-reason "<named build blocker>"` enforced by `scripts/dispatch-guard.sh`. `planning` defaults to `kimi-k3.2-flash` max (no reason needed); any lane resolving to `gemini-4-argon` needs the same reason.
- **Role classes**: `--task-class design` maps only to `designer`/`designer-fallback`; `--task-class test` maps only to `tester`/`tester-fallback` (removed from build). Both directions are gated by `dispatch-guard.sh` and `opencode-exec.sh`. Designer writes only `design/**`/approved asset briefs (zero code/HTML); tester is the only role that edits tests, test config, fixtures, snapshots. Pipeline: build -> tester -> review -> merge.
- **Remote lanes**: `build`/`build-fallback` plus read-only `audits`/`architect` lanes when a runner is configured; `review`/`planning`/`decisions`/`designer`/`tester`/`seo`/`smoke` stay local. Build runs push `opencode/<ticket>` and open the dev PR (`--no-push` suppresses); remote never merges or targets production.

---

## Bundled Agent Skills (`.agents/skills/`)

All skills needed to initialize, operate, review, and continuously improve the workspace ship inside `.agents/skills/`:

| Skill | Purpose |
|---|---|
| `workspace-setup` | Interactive setup wizard driving `SETUP.md` (repo discovery, harness/model config, brain initialization) |
| `task-intake` | Deduplicate incoming triggers, classify autonomy strength, open a ticket, assemble a Mandate brief |
| `executor-dispatch` | Preflight, queue, branch-sync, dispatch `build` and `review` executors, verify dev deploys, clean up |
| `check-catalog-review` | Review `CHECKS.md` evidence, costs, and cadences; propose enable/disable/tuning PRs |
| `continuous-improvement` | End-of-session self-improvement loop: turn friction and repeated manual steps into one brain PR |
| `grilling` / `grill-me` | Relentless design-tree interview in frontier rounds with recommended defaults |
| `ponytail` | Lazy senior dev mode: smallest complete change that solves the problem without bloat |
| `ponytail-review` | High-signal code and brain-PR review ordered by correctness, safety, scale, tests, speed, and leanness |
| `caveman` | High-density technical communication and documentation style: answer first, fluff gone, every fact kept |
| `project-skill-picker` | Recommend skills for any child repository from `~/.agents/SKILL_DIRECTORY.md` |
| `project-agent-skills-onboard` | Materialize chosen skills into a child repository and generate its managed `AGENTS.md` section |
| `project-lifecycle` | Website fork stages, gates, fork init, and versioning (owner-approved demand spec + stage roadmap first; current stage only; preview + approval evidence) |
| `frontend-design` | Vendored (Anthropic, Apache-2.0): distinctive intentional UI direction, typography, and non-templated aesthetics |
| `webapp-testing` | Vendored (Anthropic, Apache-2.0), narrowed to Playwright e2e for the tester lane |
| `qa-only` | Vendored (gstack, MIT), adapted: report-only QA with evidence; never edits code or tests |
| `i18n-localization` | Vendored (alirezarezvani/claude-skills, MIT): translation sync, plurals, hardcoded strings, pseudo-locales |

---

## Directory Map

| Path | Purpose |
|---|---|
| `README.md` | Quickstart, architecture overview, and directory reference |
| `SETUP.md` | Interactive user–agent setup script (harnesses, models, moved repos, brain initialization) |
| `FIRST_BOOT.md` | STEP 1–6 post-setup verification and preflight boot sequence |
| `AGENTS.md` | Top-level operator contract loaded automatically by coding harnesses |
| `INIT.md` | Human-owned standing rules and invariants |
| `ORCHESTRATOR.md` | Orchestrator identity, attention constitution, and 7-step operating loop |
| `ROUTING.md` | Harness seats, per-lane model routing table, fallback chains, and quota rules |
| `AUTONOMY.md` | Autonomy ladder (`L0` to `L3-lite`), `L2-dev` gates, never-list, and `/pause` kill switch |
| `CHECKS.md` | 13 upkeep (`U1–U13`) and 8 proactive (`P1–P8`) checks (all disabled by default) |
| `SERVICES.md` | Index of all platform repositories, stacks, domains, and deploy targets |
| `PLATFORM.md` | Repo-type skill/docs matrix and cross-repo consistency checklist |
| `BUSINESS.md` | Platform mission, audiences, KPIs, and hard business invariants |
| `ARCHITECTURE.md` | Platform topology diagram and intake Source abstraction |
| `DEPLOY.md` | Branch map, `L2-dev` flow, owner-only production release flow, and rollback rules |
| `ACCESS.md` | Rights matrix and token custody (`~/.config/<workspace-slug>/`) |
| `COMMS.md` | Optional one-way outbound notification categories and ticket reply protocol |
| `RISK-LOG.md` | Audit ledger of authoritative `R1/R2/R3` actions and rollback commands |
| `LESSONS.md` | Evidence-backed lessons adopted by continuous-improvement (probe contrast required) |
| `ATTENTION.md` | Human decision queue |
| `TICKETS.example.json` | Format template for gitignored operational `TICKETS.json` (legacy `TICKETS.md` migrates on first read) |
| `DECISIONS/` | Architecture Decision Records (`ADR-001` through `ADR-011`) |
| `RUNBOOKS/` | Idempotent operational runbooks (`RB-001` through `RB-006`, `QUEUE_PUMP_CRON.md`) |
| `docs/ORCHESTRATOR_GUARD.md` | 3-step governor/dispatch/ledger loop preventing direct orchestrator task edits |
| `docs/OPS_PACK.md` | Website fork ops: backups/restore drills, quota watches, update cadence, rollback per layer, incident steps, prod credential custody |
| `templates/` | Website fork templates: demand spec, stage roadmap, design blueprint, handover checklist, fork ADR-lite, scope JSON |
| `scripts/run-tests.sh` | Offline suite runner (all deterministic guard/role/queue tests, zero keys or network) |
| `.github/workflows/offline-suite.yml` | CI workflow running `scripts/run-tests.sh` on PRs and pushes |
| `.agents/skills/` | 17 bundled/vendored skills for setup, orchestration, lifecycle, design, testing, i18n, review, interviews, and child-repo onboarding |
| `.agents/tools/` | Optional integration guides (`REMOTE_RUNNER.md`, `SEARXNG.md`, `GSC.md`) |
| `.agents/SKILL_SOURCES.md` | Provenance table for vendored skills (upstream URL, pinned commit, verified license, adaptation) |
| `dsh/models/` | `dsh` orchestrator model patches (`orchestrator.yml`, `orchestrator-fallback.yml`, `digest.yml`) |
| `opencode/models/` | Per-lane `opencode` model configs (`build`, `review`, `audits`, `decisions`, `architect`, `planning`, `designer`, `tester`, `seo`, `smoke`, each with a `-fallback` file except `smoke`) |
| `scripts/` | Deterministic wrappers, preflight guards, per-repo queue, release guard, and offline test suites |

---

## Verifying the Workspace (Offline Test Suite)

Run all deterministic guard and queue tests locally (zero API keys or network calls required):

```sh
bash scripts/run-tests.sh
```

Or run each suite directly:

```sh
bash scripts/check-model-routing.sh
bash scripts/check-model-routing.test.sh
bash scripts/dispatch-guard.test.sh
bash scripts/opencode-exec.test.sh
bash scripts/repo-queue.test.sh
bash scripts/queue-pump.test.sh
bash scripts/release-guard.test.sh
bash scripts/check-brief-secrets.test.sh
bash scripts/executor-preflight.test.sh
bash scripts/test-executor-mode.sh
bash scripts/test-remote-opencode-exec.sh
bash scripts/auto-merge-deps.test.sh
bash scripts/autoclose-info-tickets.test.sh
bash scripts/role-scope.test.sh
bash scripts/check-adr-refs.test.sh
bash scripts/test-pr-provenance.sh
bash scripts/ticket-lib.test.sh
bash scripts/tests/test-opencode-exec-lock.sh
bash scripts/tests/test-orchestrator-guard.sh
```

---

## Website Product Line

The template also supports a website product line: small client sites built in forked repos. Full decisions: `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`, `.agents/skills/project-lifecycle/SKILL.md`.

- **Stack defaults**: Astro (Next.js fallback); Cloudflare Pages one project per client (Workers Static Assets fallback); Sveltia CMS + Additions under binding conditions (Strapi fleet fallback: `RUNBOOKS/RB-006-strapi-fleet.md`); v1 has no backend/auth (zero-cost runway) with Neon/Supabase/Better Auth gated by a spike when a stage needs data; Resend email, self-hosted Umami analytics, Turnstile; Workers stateless only with R2/D1/DO/KV/Queues/Hyperdrive role map.
- **Roles**: `designer` (`design/**`, zero code/HTML) -> `build` (implements design, production code) -> `tester` (owns tests/config/fixtures/snapshots) -> `review` (cross-family) -> merge. Scope is enforced mechanically at PR create, provenance audit, and merge via `.opencode-scope.json` and `scripts/role-scope.sh`; first layer is briefs + review-lane diff check.
- **Lifecycle gates**: no scaffold before owner-approved demand spec + stage roadmap; scaffold current stage only; stage ends with preview deploy + approval evidence on its ticket; new stage/version starts only on owner explicit say-so. Templates live in `templates/`.
- **Fork repo model**: `production` = Pages production branch (owner-only promotion from `dev`); `dev` = default/integration/preview/CMS publish branch during dev, flips to production at launch as a recorded delegated content exception. Forks freeze at the template version for v1 (template commit SHA stamped in fork ADR-lite).
- **Governance**: owner holds prod gates; agent prod access is read-only and scoped in orchestrator-only custody; build/designer/tester get zero production credentials. Fork SETUP offers CHECKS `U1,U5,U6,U8,U12,U13` all disabled.
- **Ops**: `docs/OPS_PACK.md` (backups + restore drills, quota watches, update cadence + auto-merge-deps, per-layer rollback, incident first steps).

## Governing Principles

- **Attention Economy**: Take as little human attention as possible; give as much value as possible. Act only when asked or when an enabled rule permits.
- **Facts Before Tokens**: Deterministic scripts and CI produce facts; models only decide and generate.
- **Orchestrator Never Writes Product Code**: The orchestrator intakes, briefs, runs preflight guards, dispatches isolated executors, enforces cross-family review, and records outcomes.
- **One Task per Repo, Zero Worktrees**: Executors run in the repo main checkout on `opencode/<ticket>`, serialized per repo via `scripts/repo-queue.sh`.
- **PRs Are the Interface**: Every code or brain change lands as a reviewed pull request. Production merges are strictly human-only.

## License

MIT — see `LICENSE`.
