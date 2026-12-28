# SETUP.md - Agent-led workspace initialization

You coding agent, do first-time setup **SABO (Super Agent Brain Orchestrating Platform)** (also invokable via `.agents/skills/workspace-setup/SKILL.md`).

Follow script phase by phase.
- **Discover facts from disk first**: never ask user info you can read directly from moved repos (`git remote -v`, branches, `package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `Dockerfile`, `.github/workflows/`).
- **Present recommended defaults** every step, user accept `yes` or specify custom values.
- After interview phases complete, show complete config plan once, get confirmation, write all files.

---

## Phase 1 - Move & Discover Platform Repositories

**Fork-first path for website work**: user start website product line / client site → fork template to client site repo first (do not move existing service repo as site). Fork init: register fork in `scripts/workspace.conf` and `.gitignore`; stamp template commit SHA in fork ADR-lite (`templates/fork-adr.md`); decide WordPress exception at fork init (criteria text only); scaffold stage one only after owner-approved demand spec + stage roadmap exist (`templates/demand-spec.md`, `templates/stage-roadmap.md`, `.agents/skills/project-lifecycle/SKILL.md`); copy `templates/opencode-scope.json` to `.opencode-scope.json`, extend `build_forbidden`. Forks freeze at template version for v1. Park account-ownership decision: decide in fork build (client-owned recommended, record in `templates/handover-checklist.md`). Branch model: `production` = Pages production branch owner-only; `dev` = default/integration/preview/CMS publish branch during dev.

1. **Workspace slug**:
   - Propose kebab-case `WORKSPACE_SLUG` from workspace directory name or platform name (e.g. `my-platform`).
   - Slug namespaces local credentials (`~/.config/<workspace-slug>/`) and digest state (`~/.local/state/<workspace-slug>/`) via `# WORKSPACE_SLUG=<slug>` at top of `scripts/workspace.conf`.
2. **Instruct the user to move their platform repositories into this workspace**:
   - Tell user:
     > *"Please move (or copy) all repositories associated with your platform into the root of this workspace directory (`$PWD`), or paste their git remote URLs if you want me to clone them via `scripts/bootstrap.sh`. Let me know once they are in place."*
3. **Auto-discover and inspect every child repository**:
   - Scan for git repos inside workspace root (excluding workspace root own `.git`):
     `find . -maxdepth 2 -name .git -not -path "./.git"`
   - User provide remote URLs instead → write them to `scripts/workspace.conf` (`<dir>|<git-remote>`), run `scripts/bootstrap.sh`.
   - Confirm no child repo registered as git submodule (`.gitmodules` must not exist).
   - For each child repo, automatically inspect:
     - Git remote URL (`git -C <dir> remote get-url origin`)
     - Default dev branch and production branch (`dev`, `main`, `production`)
     - Framework / stack (`package.json`, `pyproject.toml`, `Cargo.toml`, `go.mod`, `composer.json`, `Dockerfile`)
     - CI/CD workflows (`.github/workflows/`)
     - Existing `AGENTS.md` or `README.md`
4. **Confirm discovered repository table with the user**:
   - Show user discovered table (Repo dir, Remote URL, Stack, Default branch, Prod branch, Deploy method, Role: `frontend | backend | automation | infra`), ask any repo/domain URL need adjustment.

---

## Phase 2 - Harnesses & Model Routing (User Defines, Our Setup as Default)

5. **Prompt the user with our default Harness & Model architecture**:
   - Present pre-configured default setup clearly:
     - **Orchestrator Harness**: `dsh` (DeepSeek Harness, launched via `scripts/dsh-orchestrator.sh`)
     - **Executor Harness**: `opencode` (isolated per-ticket CLI execution via `scripts/opencode-exec.sh`, using `build` agent for edits and read-only `plan` agent for reviews/audits/decisions)
     - **Default Providers**: per `ROUTING.md` intro (`opencode-go`, free `opencode` Zen, free `nvidia` NIM by default).
     - **Default Per-Lane Model Table**: `ROUTING.md` §Routing table (single home — present it to the user; do not copy here). Orchestrator loop seat/fallback: `ROUTING.md` §Seats + `dsh/models/orchestrator.yml`.
   - Ask user:
     > *"Do you want to use our default harnesses (`dsh` orchestrator + `opencode` executor) and default model routing table, or customize any harness, provider, or per-lane model?"*
6. **Apply harness and model choices**:
   - User customize models/providers → update `dsh/models/*.yml`, `opencode/models/*.json`, `ROUTING.md` (ensure default `review` model family differs from default `build` model family per `DECISIONS/ADR-005-reviewer-diversity.md`).
   - Run `scripts/check-model-routing.sh`, confirm outputs `model routing OK`. Also checks `ROUTING.md` routing table + lane files agree, any lane whose model matches a `routing.json` `thinking_variant_models` pattern uses variant `thinking` in `opencode/models/*.json`.
   - Check credentials without printing keys (`jq 'keys' ~/.local/share/opencode/auth.json` and `gh auth status`). `gh` unauthenticated → ask user run `gh auth login` in terminal.
   - User choose custom providers outside `opencode-go` / `nvidia` → record `# ALLOWED_PROVIDERS=<comma-separated-providers>` at top of `scripts/workspace.conf`.

   - **Harness component audit** (present/absent per component; absent = record gap, do not invent machinery): system prompt (`AGENTS.md` + skills), guardrails (`scripts/` gates), memory (brain markdown + `LESSONS.md`), tool guidance (`.agents/tools/`, `ROUTING.md`), subagents (lanes in `opencode/models/`), skills (`.agents/skills/`), scripts (`scripts/`), plugins (none shipped in this template - known gap).

---

## Phase 3 - Platform Mission & Business Invariants

7. **Fill `BUSINESS.md` and `GLOSSARY.md`**:
   - Draft concise summary platform purpose from child repos `README.md`, ask user confirm/refine:
     1. Core mission, target users/customers, and revenue/value model.
     2. 2–3 hard business invariants that no agent output may ever violate.
     3. Key domain terms for `GLOSSARY.md`.


---

## Phase 4 - Autonomy, Check Catalog & Optional Integrations

8. **Autonomy confirmation (`AUTONOMY.md`)**:
   - Recommend `L2-dev` (autonomous merge to `dev` after CI green + cross-family review + zero never-list items) for repos with `dev` branch + dev CI/deploy workflow, `L1` (open PRs only; human merges) for all other repos.
   - Show 9 never-list items in `AUTONOMY.md` (DB migrations, infra/DNS, billing, GDPR/PII, mass sends, business invariants, `AUTONOMY.md` self-edits, prod merges/deploys, secrets), ask user want add project-specific items.
9. **Check catalog (`CHECKS.md`)**:
   - Present upkeep (`U1–U13`) + proactive (`P1–P8`) check groups.
   - Recommend enable zero-token governance checks `U10` (lane dispatch audit), `U11` (review provenance audit), `U13` (per-repo queue pump), leave rest `disabled` until needed. Ask which checks enable now.
   - Website forks: present recommended checks subset `U1`, `U5`, `U6`, `U8`, `U12`, `U13` - all `disabled` default. Record choice in fork.
10. **Optional integrations**:
    - Ask if the user wants to enable any optional integrations:
      - Outbound notifications (`COMMS.md` / `scripts/ticket.sh` via `NOTIFY_WEBHOOK_URL` + `NOTIFY_TOKEN` in `~/.config/<workspace-slug>/agent.env`, or Windmill via the script-scoped `WM_NOTIFY_TOKEN` in `~/.config/<workspace-slug>/windmill.env`)
      - Remote opencode build runner (`.agents/tools/REMOTE_RUNNER.md`)
      - Local SearXNG MCP web search (`.agents/tools/SEARXNG.md`)
      - Google Search Console CLI (`.agents/tools/GSC.md`)


---

## Phase 5 - Materialize Brain, Onboard Child Repo Skills & Boot

11. **Write all workspace files**:
    - Update `scripts/workspace.conf` (`# WORKSPACE_SLUG=<slug>` + `<dir>|<remote>` lines); for each non-Node repo also declare `# VERIFY_CMD_<SLUG>=<command>` / `# RELEASE_CMD_<SLUG>=<command>` (slug = dir basename uppercased, non-alnum→`_`) so `scripts/executor-preflight.sh` and `scripts/release-guard.sh` run the repo's own commands instead of npm/`package.json` defaults.
    - Update `.gitignore` to ignore every child repo directory at the workspace root.
    - Populate `AGENTS.md`, `INIT.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `ARCHITECTURE.md`, `DEPLOY.md`, `GLOSSARY.md`, `ROUTING.md`, `AUTONOMY.md`, and `CHECKS.md`. Ensure zero unfilled FILL markers remain in active sections (doctor.sh `placeholders` check).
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

- Never invent git remotes, domains, business invariants. Read moved repos first, then confirm with user.
- Never commit, print, or log API keys, tokens, passwords.
- Never register child repos as git submodules; keep plain git clones listed in `.gitignore` and `scripts/workspace.conf`.
