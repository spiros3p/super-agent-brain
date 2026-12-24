# Super Agent Workspace

A project-agnostic, plug-and-play **multi-repository platform orchestrator workspace**. Run one coordinating agent ("the orchestrator") across all repositories that make up your platform — frontend, backend, mobile, CMS, workers, and infrastructure — backed by a persistent markdown knowledge base ("the brain"), swappable harnesses and models, deterministic shell/Python guardrails, and bundled skills.

---

## Core Architecture

1. **The Brain (Markdown)** — platform knowledge base; trigger→file index: `AGENTS.md` §Open on demand. Outlives any individual model or coding harness.
2. **Swappable Seats (Harnesses & Models)** — default **dsh** orchestrator seat, **opencode** isolated per-ticket executors (`build` agent edits; read-only `plan` agent reviews/audits/decisions). Seats, defaults, customization: `ROUTING.md` §Seats + §Routing table.
3. **Deterministic Guardrails (`scripts/`)** — script index: `scripts/README.md`; offline suites: `scripts/run-tests.sh`.
4. **Zero Worktrees, Main-Checkout Queued Execution** — mechanics: `.agents/skills/executor-dispatch/SKILL.md` §Steps (step 4).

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

Setup discovers your repos and wires `scripts/workspace.conf`, `.gitignore`, `SERVICES.md`, `PLATFORM.md`, `DEPLOY.md`, `ARCHITECTURE.md`; presents harness/model defaults from `ROUTING.md` and customizes `ROUTING.md`, `dsh/models/`, `opencode/models/`; captures mission/invariants (`BUSINESS.md`, `GLOSSARY.md`); configures autonomy + check catalog (`AUTONOMY.md`, `CHECKS.md`); onboards per-repo skills. Procedure + details: `SETUP.md` Phases 1–5 (single home).

### 3. Execute First Boot

Once setup commits your tailored brain, run the preflight boot sequence:

> **`Read FIRST_BOOT.md and execute it. Go.`**

Or launch the orchestrator directly via the helper script:

```sh
./scripts/dsh-orchestrator.sh
```

---

## Default Harnesses & Model Routing (Customizable in `SETUP.md`)

Single home: `ROUTING.md` §Routing table (parity-checked against `opencode/models/*.json` by `scripts/check-model-routing.sh`). During `SETUP.md` Phase 2 you accept it or define your own harnesses, providers, and per-lane models; model slugs are not live-probed — treat defaults as a starting point. Rules: cross-family review `REVIEW.md` §Reviewer selection; flagship/architect discipline `ROUTING.md` §Lane resolution; role classes `ROUTING.md` §Lane resolution; remote lanes `.agents/tools/REMOTE_RUNNER.md` §Dispatch rule.

---

## Bundled Agent Skills (`.agents/skills/`)

All skills needed to initialize, operate, review, and continuously improve the workspace ship inside `.agents/skills/`. Each skill's frontmatter `description`/`Use when` is its purpose statement (single home — invoke by description). Groups: `AGENTS.md` §Skills. Vendored provenance/licenses: `.agents/SKILL_SOURCES.md`.

---

## Directory Map

Root brain files indexed at `AGENTS.md` §Open on demand (each file's first heading states its purpose). `DECISIONS/` ADRs, `RUNBOOKS/` ops, `docs/` (`ORCHESTRATOR_GUARD.md` governor loop, `OPS_PACK.md` fork ops), `templates/` fork templates (demand spec, stage roadmap, blueprint, handover checklist, fork ADR-lite, scope JSON), `scripts/` (index `scripts/README.md`; suites `scripts/run-tests.sh`), `.agents/skills/`, `.agents/tools/` (`REMOTE_RUNNER.md`, `SEARXNG.md`, `GSC.md`), `dsh/models/` patches, `opencode/models/` lane files. `TICKETS.example.json` templates gitignored `TICKETS.json` (legacy `TICKETS.md` migrates on first read).

---

## Verifying the Workspace (Offline Test Suite)

Zero API keys or network calls:

```sh
bash scripts/run-tests.sh
```

Suite list (single home): `scripts/run-tests.sh`; per-suite notes: `scripts/README.md`.

---

## Website Product Line

Small client sites in forked repos. Single homes: stack/fork model `DECISIONS/ADR-010-website-product-line.md`; roles/lifecycle/governance `DECISIONS/ADR-011-website-roles-and-lifecycle.md`; procedure `.agents/skills/project-lifecycle/SKILL.md`; ops `docs/OPS_PACK.md`; scaffolds `templates/`. Gate: `AGENTS.md` §Website forks (gate).

## Governing Principles

Attention economy + act/speak rules: `ORCHESTRATOR.md` §The attention constitution. Orchestrator boundary: `ORCHESTRATOR.md` §Hard boundary + `AGENTS.md` §Hard rules. PRs are the interface; production merges human-only: `REVIEW.md` + `AGENTS.md` §Hard rules.

## License

MITNC-1.0 (MIT + NO CLAUDE: MIT terms for everyone except Anthropic, PBC and affiliates) — see `LICENSE`.
