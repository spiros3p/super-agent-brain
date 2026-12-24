---
name: workspace-setup
description: >
  Interactive user-agent setup for a new Super Agent Workspace. Walks the user
  through moving or cloning associated platform repositories into the workspace,
  selecting orchestrator and executor harnesses and per-lane models (with our
  battle-tested dsh + opencode v7 table as default), populating brain markdown
  templates, configuring autonomy and check catalog, and running FIRST_BOOT.md.
  Use for "set up workspace", "run setup", "initialize workspace", /workspace-setup.
---

# Skill: workspace-setup

**Name**: workspace-setup
**Use when**: setting up this workspace for a platform for the first time, adding/removing platform repositories, or reconfiguring harnesses and models.

## Core principles

1. **Facts from disk first**: inspect moved git repositories directly (`git remote -v`, branches, `package.json` / `pyproject.toml` / `Cargo.toml` / `Dockerfile` / `.github/workflows/`) before asking the human. Never ask the human for a fact you can read from a repo.
2. **One phase at a time** (or use `.agents/skills/grilling/SKILL.md` when design decisions branch): present clear defaults so the user can reply `yes` to accept.
3. **Our setup is the default**: always propose **dsh** as the default orchestrator harness, **opencode** as the default executor harness, and the v7 model routing table (`ROUTING.md`) as the default model configuration.

## Steps

Follow `SETUP.md` end-to-end:

1. **Phase 1 — Platform repositories (Move or Clone)**:
   - Instruct the user to move their associated platform repositories into the workspace root directory (or provide git remote URLs for `scripts/bootstrap.sh`).
   - Scan the workspace root for child git repositories (`find . -maxdepth 2 -name .git`, excluding the root `.git`).
   - For each discovered repo, read its remote URL, default branch (`dev` or `main`), production branch (`production` or `main`), tech stack, and CI workflows.
   - **Fork-first website path**: if the user starts a website product line, fork this template to the client site repo first. Register the fork in `scripts/workspace.conf` + `.gitignore`, stamp the template commit SHA in the fork ADR-lite (`templates/fork-adr.md`), decide the WordPress exception at fork init (criteria text only), copy `templates/opencode-scope.json` to `.opencode-scope.json` and extend `build_forbidden`, scaffold stage one only after an owner-approved demand spec + stage roadmap (`.agents/skills/project-lifecycle/SKILL.md`). Forks freeze at the template version for v1; branch model `production` = Pages prod (owner-only), `dev` = integration/preview/CMS publish during dev. Park account ownership for fork build (client-owned recommended).
   - Populate `scripts/workspace.conf` (including `# WORKSPACE_SLUG=<slug>`), update the managed child-repo section in `.gitignore`, and fill `SERVICES.md`, `PLATFORM.md`, `DEPLOY.md`, and `ARCHITECTURE.md`.
2. **Phase 2 — Harnesses & Models (Interactive Selection with Defaults)**:
   - Present the default harness pair (**dsh** orchestrator + **opencode** executor) and default per-lane models from `ROUTING.md`:
     - Orchestrator loop: `opencode-go/deepseek-v4.1-flash` (high), fallback `nvidia/minimaxai/minimax-m3.1-flash` (high), then queue
     - Hard planning: `opencode-go/kimi-k3.2-flash` (max), fallback `nvidia/moonshotai/kimi-k3.1-pro` (high)
     - Structured decisions: `opencode-go/kimi-k3.2-flash` (max), fallback `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
     - Audits: `opencode-go/muse-ember-1.1` (high), fallback `nvidia/moonshotai/kimi-k3.1-pro` (high)
     - Build: `opencode-go/muse-ember-1.1` (high), fallback `nvidia/stepfun-ai/step-5-preview` (high)
     - Designer (`design` class, local-only, editing `build` agent): `opencode-go/deepseek-v4.1-flash` (high), fallback `nvidia/z-ai/glm-5.3-flash` (high)
     - Tester (`test` class, local-only, editing `build` agent): `opencode-go/muse-ember-1.1` (high), fallback `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
     - Architect (always reason-gated): `opencode-go/kimi-k3.2-flash` (max), fallback `nvidia/moonshotai/kimi-k3.1-pro` (high)
     - Review (cross-family, read-only `plan` agent): `opencode-go/glm-5.3-flash` (high), fallback `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
     - SEO / business: `opencode-go/deepseek-v4.1-flash` (high), fallback `nvidia/moonshotai/kimi-k3.1-pro` (high)
     - Smoke: `opencode/deepseek-v4.1-flash-free` (high)
   - Ask the user whether to keep the default setup or customize any harness, provider, or lane model.
   - Apply any customizations to `dsh/models/*.yml`, `opencode/models/*.json`, `ROUTING.md`, and `# ALLOWED_PROVIDERS=...` in `scripts/workspace.conf`.
   - Run `scripts/check-model-routing.sh`.
   - Harness component audit (present/absent; absent = record gap): system prompt, guardrails, memory, tool guidance, subagents, skills, scripts, plugins (plugins: none shipped - known gap). Mirror in `SETUP.md` Phase 2.
3. **Phase 3 — Platform Mission & Business Invariants**:
   - Ask 2–3 concise questions to fill `BUSINESS.md`, `GLOSSARY.md`, and `AGENTS.md` platform identity.
4. **Phase 4 — Autonomy, Check Catalog & Optional Integrations**:
   - Confirm the starting autonomy level in `AUTONOMY.md` (`L2-dev` for repos with a `dev` deploy pipeline, `L1` otherwise) and review the never-list.
   - Walk through `CHECKS.md` (`U1–U13`, `P1–P8`; all disabled by default) and enable any checks the user selects.
   - For website forks, present the recommended subset `U1`, `U5`, `U6`, `U8`, `U12`, `U13` - all disabled by default.
   - Ask which optional integrations to enable (Telegram/webhook notifications in `COMMS.md`, remote runner in `.agents/tools/REMOTE_RUNNER.md`, SearXNG in `.agents/tools/SEARXNG.md`, GSC in `.agents/tools/GSC.md`).
5. **Phase 5 — Child Repo Skills & First Boot**:
   - Offer to onboard per-service skills into child repositories using `.agents/skills/project-skill-picker/SKILL.md` and `.agents/skills/project-agent-skills-onboard/SKILL.md`.
   - For website forks: copy `templates/` docs into the fork, run `.agents/skills/project-lifecycle/SKILL.md` stage-start checklist, record the template commit SHA. Vendored skills (`frontend-design`, `webapp-testing`, `qa-only`, `i18n-localization`) are in `.agents/SKILL_DIRECTORY.md` with sources in `.agents/SKILL_SOURCES.md`.
   - Commit the initialized brain, run `FIRST_BOOT.md` preflight checks (including the `smoke` lane check on the clean tree), and propose one small supervised task to verify the loop end-to-end.
