# Paradev audit — portable mechanics for super-agent-brain

Source: https://github.com/paradevai/paradev @ `81222ecefe` (2026-12-26).
Method: clone read-only, structure/skills/commands/setup inventory. No code run.

## Identity correction

Paradev is **not** a super-agent-brain fork. It is a 19,501-file Electron/Turborepo
desktop app (ex-Superset, MIT) for running coding agents in parallel — concept
sibling, not code sibling. Nothing ports as code (TypeScript monorepo vs shell+
markdown brain). Portable value = agent-facing mechanics: skills, commands,
setup hooks, entrypoint conventions, status/attention patterns.

## What Paradev has

- **Parallel workspaces**: every task in own git worktree + branch + terminal.
  Try two approaches, keep better. Desktop sidebar of agent sessions.
- **Agent status**: working indicators, chime on finish, dock badge when agent
  needs attention. Sessions visible working vs waiting-on-you.
- **Review in app**: diff viewer, line-select feedback sent to agent, PR checks
  watched, merge without leaving app.
- **In-app browser**: dev-server preview per workspace port; Design mode click
  element → describe change to agent; agent can click through own work.
- **Automations** (Pro): schedule/event triggers — review request, Slack,
  Linear issue, Sentry issue, webhook. Each run opens reviewable workspace.
- **Cloud workspaces / mobile**: own cloud machine per workspace, laptop-closed
  survival, check-in/merge from iOS/Android.
- **CLI/SDK/MCP**: agents can drive whole app (create workspaces, start agents,
  read terminals) from shell, TypeScript, or MCP tools.
- **Skills** (`.agents/skills/`, 17): product-specific mostly — `decide`,
  `ticket-format`, `incident-triage`, `dev-doctor`, `cdp-verification`,
  mobile verification/record set, `db-migrations`, `trpc-compat`,
  `verify-sandbox-asleep` (TLA+ model check), `redesign`, `autumn` billing.
- **Commands** (`.agents/commands/`, 11): `ci-check`, `create-pr`,
  `respond-to-pr-comments`, `task`/`task-run` (MCP create+assign, user
  confirmation first), `canaryrelease`, `clean-neon-branches`, `draft`
  (ticket only after user accepts), `deslop`, `create-plan` (ExecPlan page).
- **Single-source tooling** (`docs/agent-tooling.md`): `.agents/commands/` +
  `.agents/skills/` canonical; `.claude/`, `.cursor/`, `.codex/` symlink/link
  to them. Per-tool discovery notes (Codex, OpenCode, Vibe, Kimi, Grok).
- **Multi-entrypoint**: `CLAUDE.md`, `CODEX.md`, `WARP.md` are one-liners `@AGENTS.md`.
- **Per-repo setup/teardown** (`.paradev/config.json` + `.paradev/*.sh` +
  `.paradev/lib/setup/steps.sh`): declarative `setup`/`teardown`/`run`/`start` commands;
  setup as named idempotent `step_*` functions (load env, check deps, install,
  write env, validate env...), shared `lib/common.sh`.
- **Provider accounts** (`docs/agent-tooling.md`): multi-login via config-dir
  pointer files (`state/default-*`), re-read at every launch, hand-exported env
  always wins, credential stores never touched.
- **Plugins**: 40 integration dirs (github, linear, slack, sentry, notion...).

## Port candidates for super-agent-brain

### P0 — cheap, immediate

1. **`decide` skill pattern** (`.agents/skills/decide/SKILL.md`): one decision
   per turn, concise file-grounded context, trade-off in one sentence, exactly
   one interactive question, 2–4 mutually exclusive options, recommendation
   first (`(Recommended)`), log each answer, closing decision table, no
   implementation during walkthrough. Brain has heavyweight `grilling`;
   `decide` is the light complement for small choices. Adapt as local skill.
2. **Commands layer** (`.agents/commands/` + symlink discovery): brain has
   skills, no commands surface. Port shapes: `ci-check` (fixers first,
   parallel checks, summary table, warnings fail too) mapped to
   `run-tests.sh` + shellcheck + routing check; `create-pr` body discipline
   (mostly already in `REVIEW.md`); `draft`-style confirm-before-create.
3. **Entrypoint one-liners**: `CLAUDE.md`/`CODEX.md` containing `@AGENTS.md`.
   Template users on other harnesses get brain free. Trivial cost.

### P1 — structural

4. **Per-repo setup/teardown hooks**: declarative per-service setup commands
   (brain analog: hooks referenced from `scripts/workspace.conf`, run by
   bootstrap/fork-init, `step_*` function pattern with validate step).
   Do together with doctor work (IDEA-018).
5. **`incident-triage` pattern**: gather signals first (deploys, error spikes,
   health), propose severity + draft status message, **stop for human
   approval**. Maps to CHECKS U1/U2/U3 + COMMS ACTION tickets. Hard stop is
   the valuable part. Adapt as local skill.
6. **`ticket-format` sections**: Context (outcome, not solution) / References
   table (source, who, link, date) / Implementation notes (Files path:line,
   Approach, Related code, Gotchas). Tightens Mandate briefs
   (`executor-dispatch` step 5) and ticket grooming.
7. **Pointer-file config pattern**: runtime pointer file re-read per launch,
   env wins, credential store untouched. Directly reusable for quota snapshot
   design (IDEA-002/003 precedence semantics).

### P2 — later

8. **Event-triggered automations concept**: schedule/event → ticket → run.
   Brain CHECKS cadence is manual; event triggers (red CI today U12) extend
   watching. Each run stays reviewable, none auto-merge.
9. **Integrations catalog**: one index page for optional integrations
   (brain has 3 tool docs; catalog pattern from their plugins list).

## Reject (conflicts with brain decisions)

- **Worktree-per-task parallel agents**: contradicts ADR-009 zero-worktree +
  single-local-executor governance. Brain chose main-checkout + queue for
  determinism; "try two approaches in parallel" does not fit 1-local cap.
- **Desktop/mobile/browser/design-mode, cloud UI**: GUI product surface.
  Remote runner already covers execution half; Telegram ACTION covers
  check-in half.
- **Product-specific skills** (`trpc-compat`, `db-migrations`, mobile
  verification/demo set, TLA+ sandbox model, `autumn` billing): no analog.
- **Plugin code** (40 TS integrations): catalog-docs concept only (P2 #9).

## Brain conflicts to respect when porting

- ADR-009 zero worktrees; max 1 local executor; review stays local.
- SSOT + thin AGENTS.md: new skills/commands get pointers, no duplicated facts.
- Vendored skills untouched; new skills are local (platform-owned).
