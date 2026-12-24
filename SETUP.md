# SETUP.md - Agent-led workspace initialization

You are the coding agent performing first-time setup of this **Super Agent Workspace** (also invokable via `.agents/skills/workspace-setup/SKILL.md`).

Follow this script phase by phase.
- **Discover facts from disk first**: never ask the user for information you can read directly from their moved repositories (`git remote -v`, branches, `package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `Dockerfile`, `.github/workflows/`).
- **Present recommended defaults** at every step so the user can accept with `yes` or specify custom values.
- After completing the interview phases, show the complete configuration plan once, get confirmation, and write all files.

---

## Phase 1 - Move & Discover Platform Repositories

**Fork-first path for website work**: if the user is starting a website product line / client site, fork this template to the client site repo first (do not move an existing service repo as the site). Fork init: register the fork in `scripts/workspace.conf` and `.gitignore`; stamp the template commit SHA in the fork ADR-lite (`templates/fork-adr.md`); decide the WordPress exception at fork init (criteria text only); scaffold stage one only after the owner-approved demand spec + stage roadmap exist (`templates/demand-spec.md`, `templates/stage-roadmap.md`, `.agents/skills/project-lifecycle/SKILL.md`); copy `templates/opencode-scope.json` to `.opencode-scope.json` and extend `build_forbidden`. Forks freeze at the template version for v1. Park the account-ownership decision: decide it in fork build (client-owned recommended, recorded in `templates/handover-checklist.md`). Branch model: `production` = Pages production branch owner-only; `dev` = default/integration/preview/CMS publish branch during dev.

1. **Workspace slug**:
   - Propose a kebab-case `WORKSPACE_SLUG` based on the workspace directory name or platform name (e.g. `my-platform`).
   - This slug namespaces local credentials (`~/.config/<workspace-slug>/`) and digest state (`~/.local/state/<workspace-slug>/`) via `# WORKSPACE_SLUG=<slug>` at the top of `scripts/workspace.conf`.
2. **Instruct the user to move their platform repositories into this workspace**:
   - Tell the user:
     > *"Please move (or copy) all repositories associated with your platform into the root of this workspace directory (`$PWD`), or paste their git remote URLs if you want me to clone them via `scripts/bootstrap.sh`. Let me know once they are in place."*
3. **Auto-discover and inspect every child repository**:
   - Scan for git repositories inside the workspace root (excluding the workspace root's own `.git`):
     `find . -maxdepth 2 -name .git -not -path "./.git"`
   - If the user provided remote URLs instead, write them to `scripts/workspace.conf` (`<dir>|<git-remote>`) and run `scripts/bootstrap.sh`.
   - Confirm no child repo is registered as a git submodule (`.gitmodules` must not exist).
   - For each child repo, automatically inspect:
     - Git remote URL (`git -C <dir> remote get-url origin`)
     - Default dev branch and production branch (`dev`, `main`, `production`)
     - Framework / stack (`package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `composer.json`, `Dockerfile`)
     - CI/CD workflows (`.github/workflows/`)
     - Existing `AGENTS.md` or `README.md`
4. **Confirm discovered repository table with the user**:
   - Show the user the discovered table (Repo dir, Remote URL, Stack, Default branch, Prod branch, Deploy method, Role: `frontend | backend | automation | infra`) and ask if any repo or domain URL needs adjustment.

---

## Phase 2 - Harnesses & Model Routing (User Defines, Our Setup as Default)

5. **Prompt the user with our default Harness & Model architecture**:
   - Present the pre-configured default setup clearly:
     - **Orchestrator Harness**: `dsh` (DeepSeek Harness, launched via `scripts/dsh-orchestrator.sh`)
     - **Executor Harness**: `opencode` (isolated per-ticket CLI execution via `scripts/opencode-exec.sh`, using `build` agent for edits and read-only `plan` agent for reviews/audits/decisions)
     - **Default Providers**: `opencode-go` (OpenCode Go Plus), `opencode` (free OpenCode Zen), and `nvidia` (free NVIDIA NIM)
     - **Default Per-Lane Model Table**:
       - Orchestrator loop (`dsh/models/orchestrator.yml`): `opencode-go/deepseek-v4.1-flash` (high) | fallback: `nvidia/minimaxai/minimax-m3.1-flash` (high) | then queue
       - `planning`: `opencode-go/kimi-k3.2-flash` (max) | fallback: `nvidia/moonshotai/kimi-k3.1-pro` (high)
       - `decisions`: `opencode-go/kimi-k3.2-flash` (max) | fallback: `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
       - `audits`: `opencode-go/muse-ember-1.1` (high) | fallback: `nvidia/moonshotai/kimi-k3.1-pro` (high)
       - `build`: `opencode-go/muse-ember-1.1` (high) | fallback: `nvidia/stepfun-ai/step-5-preview` (high)
       - `designer` (exclusive `design` class, local-only, editing `build` agent): `opencode-go/deepseek-v4.1-flash` (high) | fallback: `nvidia/z-ai/glm-5.3-flash` (high)
       - `tester` (exclusive `test` class, local-only, editing `build` agent): `opencode-go/muse-ember-1.1` (high) | fallback: `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
       - `architect`: `opencode-go/kimi-k3.2-flash` (max, always reason-gated) | fallback: `nvidia/moonshotai/kimi-k3.1-pro` (high)
       - `review` (cross-family read-only `plan` agent): `opencode-go/glm-5.3-flash` (high) | fallback: `nvidia/minimaxai/minimax-m3.1-flash` (thinking)
       - `seo`: `opencode-go/deepseek-v4.1-flash` (high) | fallback: `nvidia/moonshotai/kimi-k3.1-pro` (high)
       - `smoke`: `opencode/deepseek-v4.1-flash-free` (high)
   - Ask the user:
     > *"Do you want to use our default harnesses (`dsh` orchestrator + `opencode` executor) and default model routing table, or customize any harness, provider, or per-lane model?"*
6. **Apply harness and model choices**:
   - If the user customizes models or providers, update `dsh/models/*.yml`, `opencode/models/*.json`, and `ROUTING.md` (ensuring the default `review` model family differs from the default `build` model family per `DECISIONS/ADR-005-reviewer-diversity.md`).
   - Run `scripts/check-model-routing.sh` and confirm it outputs `model routing OK`. It also checks that `ROUTING.md`'s routing table and the lane files agree, and that any `minimax-m3.1-flash` lane uses variant `thinking` in `opencode/models/*.json`.
   - Check credentials without printing keys (`jq 'keys' ~/.local/share/opencode/auth.json` and `gh auth status`). If `gh` is unauthenticated, ask the user to run `gh auth login` in their terminal.
   - If the user chose custom providers outside `opencode-go` / `nvidia`, record `# ALLOWED_PROVIDERS=<comma-separated-providers>` at the top of `scripts/workspace.conf`.

   - **Harness component audit** (present/absent per component; absent = record the gap, do not invent machinery): system prompt (`AGENTS.md` + skills), guardrails (`scripts/` gates), memory (brain markdown + `LESSONS.md`), tool guidance (`.agents/tools/`, `ROUTING.md`), subagents (lanes in `opencode/models/`), skills (`.agents/skills/`), scripts (`scripts/`), plugins (none shipped in this template - known gap).
---

## Phase 3 - Platform Mission & Business Invariants

7. **Fill `BUSINESS.md` and `GLOSSARY.md`**:
   - Draft a concise summary of what the platform does based on the child repos' `README.md` files, and ask the user to confirm or refine:
     1. Core mission, target users/customers, and revenue/value model.
     2. 2–3 hard business invariants that no agent output may ever violate.
     3. Key domain terms for `GLOSSARY.md`.

---

## Phase 4 - Autonomy, Check Catalog & Optional Integrations

8. **Autonomy confirmation (`AUTONOMY.md`)**:
   - Recommend `L2-dev` (autonomous merge to `dev` after CI green + cross-family review + zero never-list items) for repos that have a `dev` branch and dev CI/deploy workflow, and `L1` (open PRs only; human merges) for all other repos.
   - Show the 9 never-list items in `AUTONOMY.md` (DB migrations, infra/DNS, billing, GDPR/PII, mass sends, business invariants, `AUTONOMY.md` self-edits, prod merges/deploys, secrets) and ask if the user wants to add any project-specific items.
9. **Check catalog (`CHECKS.md`)**:
   - Present the upkeep (`U1–U13`) and proactive (`P1–P8`) check groups.
   - Recommend enabling zero-token governance checks `U10` (lane dispatch audit), `U11` (review provenance audit), and `U13` (per-repo queue pump) while leaving the rest `disabled` until needed. Ask which checks to enable now.
   - For website forks, present the recommended checks subset `U1`, `U5`, `U6`, `U8`, `U12`, `U13` - all `disabled` by default. Record the choice in the fork.
10. **Optional integrations**:
    - Ask if the user wants to enable any optional integrations:
      - Outbound notifications (`COMMS.md` / `scripts/ticket.sh` via `NOTIFY_WEBHOOK_URL` + `NOTIFY_TOKEN` in `~/.config/<workspace-slug>/agent.env`, or Windmill via the script-scoped `WM_NOTIFY_TOKEN` in `~/.config/<workspace-slug>/windmill.env`)
      - Remote opencode build runner (`.agents/tools/REMOTE_RUNNER.md`)
      - Local SearXNG MCP web search (`.agents/tools/SEARXNG.md`)
      - Google Search Console CLI (`.agents/tools/GSC.md`)

---

## Phase 5 - Materialize Brain, Onboard Child Repo Skills & Boot

11. **Write all workspace files**:
    - Update `scripts/workspace.conf` (`# WORKSPACE_SLUG=<slug>` + `<dir>|<remote>` lines).
    - Update `.gitignore` to ignore every child repo directory at the workspace root.
    - Populate `AGENTS.md`, `INIT.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `ARCHITECTURE.md`, `DEPLOY.md`, `GLOSSARY.md`, `ROUTING.md`, `AUTONOMY.md`, and `CHECKS.md`. Ensure zero unfilled `[FILL: ...]` markers remain in active sections.
    - Initialize `TICKETS.json` from `TICKETS.example.json` (verify `git check-ignore TICKETS.json` succeeds).
12. **Child repository skill onboarding (optional, recommended)**:
    - If `~/.agents/SKILL_DIRECTORY.md` is present, offer to run `.agents/skills/project-skill-picker/SKILL.md` and `.agents/skills/project-agent-skills-onboard/SKILL.md` on each child repository that lacks an `AGENTS.md` managed skills section.
    - For website forks: copy `templates/` docs into the fork, run `.agents/skills/project-lifecycle/SKILL.md` stage-start checklist, and record the template commit SHA. Vendored skills (`frontend-design`, `webapp-testing`, `qa-only`, `i18n-localization`) are listed in `.agents/SKILL_DIRECTORY.md` with sources in `.agents/SKILL_SOURCES.md`.
13. **Commit, smoke-test, and hand off to `FIRST_BOOT.md`**:
    - Commit the configured brain files to the workspace repository with a clear commit message (a clean working tree is required before running `scripts/opencode-exec.sh`).
    - If `opencode` is installed and authenticated, run a quick smoke test on the clean tree:
      `scripts/opencode-exec.sh --lane smoke --ticket setup-smoke --dir "$PWD" --task-class unknown -- "Reply with exactly: OK"`
      then clean up `.opencode-exec/setup-smoke/` and delete the temporary branch (`git branch -D opencode/setup-smoke`).
    - Execute `FIRST_BOOT.md` (or prompt the user to run `Read FIRST_BOOT.md and execute it. Go.`) and propose one small, low-risk first task to verify the orchestrator -> executor -> review -> PR loop end to end.

---

## Rules for the Setup Agent

- Never invent git remotes, domains, or business invariants. Read from the moved repos first, then confirm with the user.
- Never commit, print, or log API keys, tokens, or passwords.
- Never register child repositories as git submodules; they must stay plain git clones listed in `.gitignore` and `scripts/workspace.conf`.
