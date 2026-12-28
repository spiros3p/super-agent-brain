# SABO — Super Agent Brain Orchestrating Platform

![SABO banner](ASSETS/sabo-social-image-preview-banner.jpeg)

[![Offline suite](https://github.com/spiros3p/super-agent-brain/actions/workflows/offline-suite.yml/badge.svg)](https://github.com/spiros3p/super-agent-brain/actions/workflows/offline-suite.yml) [![Release](https://img.shields.io/github/v/release/spiros3p/super-agent-brain)](https://github.com/spiros3p/super-agent-brain/releases) [![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue)](LICENSE)

Self-hosted multi-repo agent orchestration with deterministic guardrails, a Markdown brain, and swappable model harnesses.

Project-agnostic, plug-and-play **multi-repository platform orchestrator workspace**. Run one coordinating agent ("the orchestrator") across all platform repos — frontend, backend, mobile, CMS, workers, infrastructure — backed by persistent markdown knowledge base ("the brain"), swappable harnesses/models, deterministic shell/Python guardrails, bundled skills. Positioning/ICP/non-goals: `docs/PRODUCT.md`.

---

## Core Architecture

1. **The Brain (Markdown)** — platform knowledge base; trigger→file index: `AGENTS.md` §Open on demand. Outlives any model/harness.
2. **Swappable Seats (Harnesses & Models)** — default **dsh** orchestrator seat, **opencode** isolated per-ticket executors (`build` agent edits; read-only `plan` agent reviews/audits/decisions). Seats, defaults, customization: `ROUTING.md` §Seats + §Routing table.
3. **Deterministic Guardrails (`scripts/`)** — script index: `scripts/README.md`; offline suites: `scripts/run-tests.sh`.
4. **Zero Worktrees, Main-Checkout Queued Execution** — mechanics: `.agents/skills/executor-dispatch/SKILL.md` §Steps (step 4).

```mermaid
flowchart LR
    A["Intake<br/>dsh orchestrator"] --> B["dispatch-guard<br/>dsh orchestrator"]
    B --> C["Executor<br/>opencode build"]
    C --> D["Review<br/>opencode plan"]
    D --> E["Merge to dev"]
    E --> A
```

---

## Plug-and-Play Quickstart

### 1. Clone, doctor, demo, init

```sh
git clone https://github.com/spiros3p/super-agent-brain.git sabo
cd sabo
./scripts/sabo doctor
./scripts/sabo demo
./scripts/sabo init
```

`sabo init` (existing repos): detects child repos in workspace dir, writes `scripts/workspace.conf` + `.gitignore` entries only (`.bak` on change, idempotent; `--dry-run` prints plan). Alternative manual path: move/clone platform repos into workspace dir first (`mv /path/to/your-web-app ./`, etc. — or prepare git remote URLs so setup can clone them), then run `./scripts/sabo init`.

### 2. Run interactive User–Agent Setup (`SETUP.md` path)

Start coding agent (`dsh`, `opencode`, Claude Code, or Cursor) at workspace root, prompt:

> **`Read SETUP.md and run /workspace-setup with me.`**

Setup discovers repos, wires `scripts/workspace.conf`, `.gitignore`, `SERVICES.md`, `PLATFORM.md`, `DEPLOY.md`, `ARCHITECTURE.md`; presents harness/model defaults from `ROUTING.md`, customizes `ROUTING.md`, `dsh/models/`, `opencode/models/`; captures mission/invariants (`BUSINESS.md`, `GLOSSARY.md`); configures autonomy + check catalog (`AUTONOMY.md`, `CHECKS.md`); onboards per-repo skills. Procedure/details: `SETUP.md` Phases 1–5 (single home).

### 3. Execute First Boot

Once setup commits tailored brain, run preflight boot sequence:

> **`Read FIRST_BOOT.md and execute it. Go.`**

Or launch orchestrator directly via helper script:

```sh
./scripts/dsh-orchestrator.sh
```

---

## Default Harnesses & Model Routing (Customizable in `SETUP.md`)

Single home: `ROUTING.md` §Routing table (parity-checked against `opencode/models/*.json` by `scripts/check-model-routing.sh`). During `SETUP.md` Phase 2 accept it or define own harnesses, providers, per-lane models; minimal profile slug `opencode-go/deepseek-v4.1-flash` is probe-verified (`ALLOW_NETWORK=1`, S4); richer default slugs are not live-verified — treat as starting points. Rules: cross-family review `REVIEW.md` §Reviewer selection; flagship/architect discipline `ROUTING.md` §Lane resolution; role classes `ROUTING.md` §Lane resolution; remote lanes `.agents/tools/REMOTE_RUNNER.md` §Dispatch rule.

---

## Bundled Agent Skills (`.agents/skills/`)

All skills needed to initialize, operate, review, continuously improve workspace ship inside `.agents/skills/`. Each skill frontmatter `description`/`Use when` = purpose statement (single home — invoke by description). Groups: `AGENTS.md` §Skills. Vendored provenance/licenses: `.agents/SKILL_SOURCES.md`.

---

## Directory Map

Root brain files indexed at `AGENTS.md` §Open on demand (each file first heading states purpose). `DECISIONS/` ADRs, `RUNBOOKS/` ops, `docs/` (`ORCHESTRATOR_GUARD.md` governor loop, `OPS_PACK.md` fork ops), `templates/` fork templates (demand spec, stage roadmap, blueprint, handover checklist, fork ADR-lite, scope JSON), `scripts/` (index `scripts/README.md`; suites `scripts/run-tests.sh`), `.agents/skills/`, `.agents/tools/` (`REMOTE_RUNNER.md`, `SEARXNG.md`, `GSC.md`), `dsh/models/` patches, `opencode/models/` lane files. `TICKETS.example.json` templates gitignored `TICKETS.json` (legacy `TICKETS.md` migrates on first read).

---

## Verifying the Workspace (Offline Test Suite)

Zero API keys or network calls:

```sh
bash scripts/run-tests.sh
```

Suite list (generated, single home): `scripts/README.md` §Offline suites (generated) — `scripts/generate-suite-list.sh` from same discovery as `scripts/run-tests.sh`; per-script notes: `scripts/README.md`.

---

## Website Product Line

Small client sites in forked repos. Single homes: stack/fork model `DECISIONS/ADR-010-website-product-line.md`; roles/lifecycle/governance `DECISIONS/ADR-011-website-roles-and-lifecycle.md`; procedure `.agents/skills/project-lifecycle/SKILL.md`; ops `docs/OPS_PACK.md`; scaffolds `templates/`. Gate: `AGENTS.md` §Website forks (gate).

## Governing Principles

Attention economy + act/speak rules: `ORCHESTRATOR.md` §The attention constitution. Orchestrator boundary: `ORCHESTRATOR.md` §Hard boundary + `AGENTS.md` §Hard rules. PRs interface; production merges human-only: `REVIEW.md` + `AGENTS.md` §Hard rules.

## Claims & enforcement

Every architecture/governing claim above maps to evidence path below, or marked `roadmap` — no bare claims.

| Claim | Evidence / enforcement |
|---|---|
| Brain = persistent markdown, outlives model/harness; trigger→file index | `AGENTS.md` §Open on demand (index) |
| Swappable seats `dsh`/`opencode`, `build` edits / `plan` read-only review | `ROUTING.md` §Routing table + §Seats; `scripts/check-model-routing.sh` + `scripts/check-model-routing.test.sh` |
| Routing table/lane parity; richer slugs opt-in until verified | `scripts/check-model-routing.sh` (profile + per-slug verification table, `ROUTING.md` §Verified-minimal profile); probe `ALLOW_NETWORK=1` |
| Deterministic guardrails in `scripts/`; offline suite, zero keys/network | `scripts/README.md`; `scripts/run-tests.sh` + `scripts/generate-suite-list.test.sh` |
| Zero worktrees, main-checkout queued execution | `DECISIONS/ADR-009-zero-worktree-queued-execution.md`; `.agents/skills/executor-dispatch/SKILL.md` §Steps step 4; `scripts/main-dir.sh` + `scripts/repo-queue.test.sh` |
| Front door `sabo doctor|demo|init` works offline / non-interactive | `scripts/sabo.test.sh`, `scripts/doctor.test.sh`, `scripts/demo.test.sh`, `scripts/init.test.sh` |
| Setup discovers repos, wires conf/brain files; first boot preflight | `SETUP.md` Phases 1–5; `FIRST_BOOT.md`; residue lint `scripts/check-residue.sh` + `scripts/check-residue.test.sh`; doctor `placeholders` check (`scripts/doctor.sh` + `scripts/doctor.test.sh`) (`roadmap`: no full automated setup-completeness checker) |
| Bundled skills ship in `.agents/skills/` | `.agents/skills/`; provenance `.agents/SKILL_SOURCES.md`; drift check `scripts/check-skills-drift.sh` (`CHECKS.md` U15, default-disabled — owner enables per-check) |
| Cross-family review; reviewer ≠ builder family | `DECISIONS/ADR-005-reviewer-diversity.md`; `scripts/check-model-routing.sh`; `REVIEW.md` §Reviewer selection |
| Attention economy act/speak rules | `ORCHESTRATOR.md` §The attention constitution (`roadmap`: policy doc, no automated guard) |
| Orchestrator direct-action allowlist (closed); dispatch = executor only | `ORCHESTRATOR.md` §Hard boundary; `scripts/orchestrator-governor.sh` + `scripts/tests/test-orchestrator-guard.sh` |
| Pre-dispatch gate, never bypass | `ORCHESTRATOR.md` §Mandatory dispatch preflight; `scripts/dispatch-guard.sh` + `scripts/dispatch-guard.test.sh` |
| PRs = interface; production merges human-only | `scripts/pr-merge.sh` refuses `production` base; `REVIEW.md` + `AGENTS.md` §Hard rules |
| Website fork stage gates (no scaffold before approved spec/roadmap) | `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`, `.agents/skills/project-lifecycle/SKILL.md` (`roadmap`: documented gate, no automated fork-gate checker) |
| License AGPL-3.0-only + commercial | `LICENSE`; `COMMERCIAL.md`; `DECISIONS/ADR-014-license-agpl-commercial.md` (ADR-012 superseded) |

## License

AGPL-3.0-only + commercial — see `LICENSE` and `COMMERCIAL.md`. Community edition under AGPL-3.0-only; commercial license by separate agreement, no pricing published. v0.1.0 was released under MITNC-1.0 and remains so (`DECISIONS/ADR-014-license-agpl-commercial.md`).
