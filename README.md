# SABO — Super Agent Brain Orchestrating Platform

![SABO banner](ASSETS/sabo-social-image-preview-banner.jpeg)

[![Offline suite](https://github.com/spiros3p/super-agent-brain/actions/workflows/offline-suite.yml/badge.svg)](https://github.com/spiros3p/super-agent-brain/actions/workflows/offline-suite.yml) [![Release](https://img.shields.io/github/v/release/spiros3p/super-agent-brain)](https://github.com/spiros3p/super-agent-brain/releases) [![License: AGPL-3.0-only](https://img.shields.io/badge/license-AGPL--3.0--only-blue)](LICENSE)

Self-hosted multi-repo agent orchestration with deterministic guardrails, a Markdown brain, and swappable model harnesses.

Project-agnostic, plug-and-play **multi-repository platform orchestrator workspace**. Run one coordinating agent ("the orchestrator") across all platform repos — frontend, backend, mobile, CMS, workers, infrastructure — backed by persistent markdown knowledge base ("the brain"), swappable harnesses/models, deterministic shell/Python guardrails, bundled skills. Positioning/ICP/non-goals: `docs/PRODUCT.md`.

## Core Architecture

1. **The Brain (Markdown)** — platform knowledge base; trigger→file index: `AGENTS.md` §Open on demand. Outlives any model/harness.
2. **Swappable Seats (Harnesses & Models)** — default **dsh** orchestrator seat, **opencode** executors with per-(repo,ticket) evidence state + persistent per-(repo×role) model sessions (review lanes ephemeral per-run since sonnet-audit-2 P2-2; `build` agent edits; read-only `plan` agent reviews/audits/decisions). Seats/customization: `ROUTING.md` §Seats + §Routing table.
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

## Plug-and-Play Quickstart

### 1. Clone, doctor, demo, init

```sh
git clone https://github.com/spiros3p/super-agent-brain.git sabo
cd sabo
./scripts/sabo doctor
./scripts/sabo demo
./scripts/sabo init
```

`sabo init` (existing repos): detects child repos, writes `scripts/workspace.conf` + `.gitignore` (`.bak` on change, idempotent; `--dry-run` prints plan), scaffolds `.opencode-scope.json` per child repo lacking one (commit it to the base branch), activates the tracked pre-push gate (direct pushes to `main` run the local suite first), and offers a print-only ruleset payload (protects `main`+`dev`); details: `scripts/README.md` `init.sh` row. Manual alternative: move/clone platform repos into workspace dir first, then `./scripts/sabo init`.

### 2. Run interactive User–Agent Setup (`SETUP.md` path)

Start coding agent (`dsh`, `opencode`, Claude Code, or Cursor) at workspace root, prompt: **`Read SETUP.md and run /workspace-setup with me.`** Setup wires `scripts/workspace.conf`, `.gitignore`, `PLATFORM.md`, `BUSINESS.md`, `OPERATIONS.md`; defaults/customization: `ROUTING.md`, `AUTONOMY.md`, `CHECKS.md`. Procedure: `SETUP.md` Phases 1–5 (single home).

### 3. Execute First Boot

Once setup commits tailored brain, run: **`Read FIRST_BOOT.md and execute it. Go.`** Or launch orchestrator directly: `./scripts/dsh-orchestrator.sh`.

## Default Harnesses & Model Routing (Customizable in `SETUP.md`)

Single home: `ROUTING.md` §Routing table (parity-checked vs `opencode/models/*.json` by `scripts/check-model-routing.sh`). Setup Phase 2: accept defaults or define own harnesses/providers/lane models; minimal profile `opencode-go/deepseek-v4.1-flash` probe-verified, richer slugs opt-in.

## Bundled Agent Skills (`.agents/skills/`)

All skills ship in `.agents/skills/`; purpose = frontmatter `description`/`Use when` (single home). Groups: `AGENTS.md` §Skills. Provenance/licenses: `.agents/SKILL_SOURCES.md`.

## Directory Map

Root brain files: `AGENTS.md` §Open on demand. `DECISIONS/` ADRs, `RUNBOOKS.md` ops, `docs/` (`OPS_PACK.md` fork ops; governor loop in `ORCHESTRATOR.md` §Governor loop), `templates/` fork scaffolds, `scripts/` (index `scripts/README.md`), `.agents/skills/`, `.agents/tools/` (`INTEGRATIONS.md`), `dsh/models/`, `opencode/models/`. `TICKETS.example.json` templates gitignored `TICKETS.json`.

## Verifying the Workspace (Offline Test Suite)

Zero API keys or network calls: `bash scripts/run-tests.sh`. Suite list (generated, single home): `scripts/README.md` §Offline suites (generated).

## Website Product Line

Small client sites in forked repos. Single homes: stack/fork model `DECISIONS/ADR-010-website-product-line.md`; roles/lifecycle `DECISIONS/ADR-011-website-roles-and-lifecycle.md`; procedure `.agents/skills/project-lifecycle/SKILL.md`; ops `docs/OPS_PACK.md`; scaffolds `templates/`. Gate: `AGENTS.md` §Website forks (gate).

## Governing Principles

Attention economy/act-speak: `ORCHESTRATOR.md` §The attention constitution. Boundary: `ORCHESTRATOR.md` §Hard boundary + `AGENTS.md` §Hard rules. PRs interface; production merges human-only: `REVIEW.md`.

## Claims & enforcement

Every claim above maps to evidence path below, or marked `roadmap` — no bare claims.

| Claim | Evidence / enforcement |
|---|---|
| Brain = persistent markdown, outlives model/harness; trigger→file index | `AGENTS.md` §Open on demand |
| Swappable seats `dsh`/`opencode`, `build` edits / `plan` read-only review | `ROUTING.md` §Routing table + §Seats; `scripts/check-model-routing.sh` |
| Routing table/lane parity; richer slugs opt-in until verified | `scripts/check-model-routing.sh`; `ROUTING.md` §Verified-minimal profile |
| Deterministic guardrails in `scripts/`; offline suite, zero keys/network | `scripts/README.md`; `scripts/run-tests.sh` |
| Zero worktrees, main-checkout queued execution | `DECISIONS/ADR-009-zero-worktree-queued-execution.md`; `.agents/skills/executor-dispatch/SKILL.md` step 4; `scripts/main-dir.sh` |
| Front door `sabo doctor|demo|init` works offline / non-interactive | `scripts/sabo.test.sh`, `scripts/doctor.test.sh`, `scripts/demo.test.sh`, `scripts/init.test.sh` |
| Setup discovers repos, wires conf/brain files; first boot preflight | `SETUP.md` Phases 1–5; `FIRST_BOOT.md`; `scripts/check-residue.sh`; doctor `placeholders` (`roadmap`: no full setup-completeness checker) |
| Bundled skills ship in `.agents/skills/` | `.agents/skills/`; `.agents/SKILL_SOURCES.md`; `scripts/check-skills-drift.sh` (U15, default-disabled) |
| Cross-family review; reviewer ≠ builder family | `DECISIONS/ADR-005-reviewer-diversity.md`; `scripts/check-model-routing.sh`; `REVIEW.md` §Reviewer selection |
| Attention economy act/speak rules | `ORCHESTRATOR.md` §The attention constitution (`roadmap`: policy doc, no automated guard) |
| Orchestrator direct-action allowlist (closed); dispatch = executor only | `ORCHESTRATOR.md` §Hard boundary; `scripts/orchestrator-governor.sh` |
| Pre-dispatch gate, never bypass | `ORCHESTRATOR.md` §Mandatory dispatch preflight; `scripts/dispatch-guard.sh` |
| PRs = interface; production merges human-only | `scripts/pr-merge.sh` refuses `production` base; `REVIEW.md` |
| Website fork stage gates (no scaffold before approved spec/roadmap) | `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`, `.agents/skills/project-lifecycle/SKILL.md` (`roadmap`: documented gate, no automated fork-gate checker) |
| License AGPL-3.0-only + commercial | `LICENSE`; `COMMERCIAL.md`; `DECISIONS/ADR-014-license-agpl-commercial.md` (ADR-012 superseded) |

## License

AGPL-3.0-only + commercial — see `LICENSE` and `COMMERCIAL.md`. Community edition under AGPL-3.0-only; commercial license by separate agreement, no pricing published. v0.1.0 was released under MITNC-1.0 and remains so (`DECISIONS/ADR-014-license-agpl-commercial.md`).
