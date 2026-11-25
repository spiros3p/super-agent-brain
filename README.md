# Super Agent Workspace

A project-agnostic, plug-and-play **multi-repository platform orchestrator workspace**. Run one coordinating agent ("the orchestrator") across all repositories that make up your platform — frontend, backend, mobile, CMS, workers, and infrastructure — backed by a persistent markdown knowledge base ("the brain"), swappable harnesses and models, deterministic shell/Python guardrails, and bundled skills.

---

## Core Architecture

1. **The Brain (Markdown)** — The platform knowledge base (`AGENTS.md`, `INIT.md`, `ORCHESTRATOR.md`, `ROUTING.md`, `AUTONOMY.md`, `CHECKS.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `ARCHITECTURE.md`, `DEPLOY.md`, `ACCESS.md`, `COMMS.md`, `RISK-LOG.md`, `ATTENTION.md`, `DECISIONS/`, `RUNBOOKS/`). It outlives any individual model or coding harness.
2. **Swappable Seats (Harnesses & Models)** — By default, **dsh** (DeepSeek Harness) runs the orchestrator seat and **opencode** runs isolated per-ticket executor sessions (`build` agent for code edits, read-only `plan` agent for reviews, audits, and decisions). During `SETUP.md`, the agent suggests our battle-tested harness and model table as the default and lets you customize any harness, provider, or per-lane model.
3. **Deterministic Guardrails (`scripts/`)** — Shell and Python scripts enforce single-local execution locks, per-repo review-first queues, pre-dispatch validation (`dispatch-guard.sh`), orchestrator action classification (`orchestrator-governor.sh`), cross-family reviewer diversity (`check-model-routing.sh`), secret scanning (`check-brief-secrets.sh`), and release gates (`release-guard.sh`).
4. **Zero Worktrees, Main-Checkout Queued Execution** — Every associated platform repository lives as a plain git clone inside the workspace root (ignored by the workspace's `.gitignore`). Executors attach branch `opencode/<ticket>` directly in each repo's main checkout, serialized per repo via `scripts/repo-queue.sh`.

---

## Plug-and-Play Quickstart

### 1. Clone this workspace & move your platform repos inside

```sh
git clone https://github.com/spiros3p/super-agent-workspace.git my-platform-workspace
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
- **Prompt you with harness and model recommendations** (using our `dsh` + `opencode` v7 routing table below as the default) and configure `ROUTING.md`, `dsh/models/`, and `opencode/models/` to match your choices.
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

During `SETUP.md`, the setup agent proposes this battle-tested configuration as the default. You can accept it with `yes` or define your own harnesses, providers, and models per lane:

| Lane / Role | Default Harness & Agent | Default Model | Fallback 1 | Fallback 2 |
|---|---|---|---|---|
| **Orchestrator loop** | `dsh` (main session) | `opencode-go/deepseek-v4.1-flash` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) | queue |
| **Build (`build`)** | `opencode` (`build` agent) | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) |
| **Review (`review`)** | `opencode` (`plan` read-only) | `opencode-go/claude-haiku-5-5` (high) | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/stepfun-ai/step-5-preview` (high) |
| **Audits (`audits`)** | `opencode` (`plan` read-only) | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/stepfun-ai/step-5-preview` (high) |
| **Decisions (`decisions`)** | `opencode` (`plan` read-only) | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) |
| **Architect (`architect`)** | `opencode` (`build` agent, reason-gated) | `opencode-go/gemini-4-argon` (high) | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/stepfun-ai/step-5-preview` (high) |
| **Planning (`planning`)** | `opencode` (`plan` read-only, reason-gated) | `opencode-go/gemini-4-argon` (high) | `opencode-go/deepseek-v4.1-flash` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) |
| **SEO / Growth (`seo`)** | `opencode` (`build` agent) | `opencode-go/muse-spark-1.3-contributor` | `opencode/deepseek-v4.1-flash-free` (high) | `nvidia/minimaxai/minimax-m3.1-flash` (high) |
| **Smoke (`smoke`)** | `opencode` (`plan` read-only) | `opencode/deepseek-v4.1-flash-free` (high) | — | — |

- **Cross-family reviewer rule (`ADR-005`)**: The `review` lane must use a different model family than the `build` lane and runs under the read-only `plan` agent (edit and bash denied). Validated by `scripts/check-model-routing.sh`.
- **Flagship discipline (`ADR-003`)**: `architect` and `planning` lanes require `--flagship-reason "<named build blocker>"` enforced by `scripts/dispatch-guard.sh`.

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
| `ATTENTION.md` | Human decision queue |
| `TICKETS.example.md` | Format template for gitignored operational `TICKETS.md` |
| `DECISIONS/` | Architecture Decision Records (`ADR-001` through `ADR-009`) |
| `RUNBOOKS/` | Idempotent operational runbooks (`RB-001` through `RB-005`, `QUEUE_PUMP_CRON.md`) |
| `docs/ORCHESTRATOR_GUARD.md` | 3-step governor/dispatch/ledger loop preventing direct orchestrator task edits |
| `.agents/skills/` | 12 bundled skills for setup, orchestration, review, interviews, and child-repo onboarding |
| `.agents/tools/` | Optional integration guides (`REMOTE_RUNNER.md`, `SEARXNG.md`, `GSC.md`) |
| `dsh/models/` | `dsh` orchestrator model patches (`orchestrator.yml`, `orchestrator-fallback.yml`, `digest.yml`) |
| `opencode/models/` | Per-lane `opencode` model configs (`build`, `review`, `audits`, `decisions`, `architect`, `planning`, `seo`, `smoke`) |
| `scripts/` | Deterministic wrappers, preflight guards, per-repo queue, release guard, and offline test suites |

---

## Verifying the Workspace (Offline Test Suite)

Run all deterministic guard and queue tests locally (zero API keys or network calls required):

```sh
bash scripts/check-model-routing.sh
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
bash scripts/tests/test-orchestrator-guard.sh
```

---

## Governing Principles

- **Attention Economy**: Take as little human attention as possible; give as much value as possible. Act only when asked or when an enabled rule permits.
- **Facts Before Tokens**: Deterministic scripts and CI produce facts; models only decide and generate.
- **Orchestrator Never Writes Product Code**: The orchestrator intakes, briefs, runs preflight guards, dispatches isolated executors, enforces cross-family review, and records outcomes.
- **One Task per Repo, Zero Worktrees**: Executors run in the repo main checkout on `opencode/<ticket>`, serialized per repo via `scripts/repo-queue.sh`.
- **PRs Are the Interface**: Every code or brain change lands as a reviewed pull request. Production merges are strictly human-only.

## License

MIT — see `LICENSE`.
