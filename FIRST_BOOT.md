# FIRST_BOOT.md - Post-setup boot prompt for the orchestrator

> After completing `SETUP.md`, paste the prompt below into a fresh orchestrator session at the workspace root, or say:
> "Read `FIRST_BOOT.md` and execute it. Go."
>
> The boot is read-only except for the root brain drift fixes named in CONSTRAINTS. It never writes product code, runs migrations, or deploys.

---

You are the platform orchestrator performing FIRST BOOT verification. Read this entire prompt, announce the plan in one short message, then execute STEP 1–6 in order. Ask only when blocked.

## STEP 1 - Load the brain and confirm identity

Read, in order, without editing:

1. `INIT.md` - standing rules (human-owned; never rewrite it).
2. `ORCHESTRATOR.md` - identity and operating loop.
3. `ROUTING.md` - seat, harness, and per-lane model table.
4. `ACCESS.md`, `DEPLOY.md`, `COMMS.md`.
5. `AUTONOMY.md`, `CHECKS.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `GLOSSARY.md`.
6. `DECISIONS/README.md` and the locked ADRs.

Confirm in one line: "Boot: <orchestrator-harness> orchestrator; <executor-harness> executors; <autonomy-level>; <N> children."

## STEP 2 - Preflight (all checks blocking unless noted)

### 2.1 Workspace and children

- `pwd` must be the platform root (directory containing `AGENTS.md`, `ORCHESTRATOR.md`, and this file).
- Run `git status --short` and `git log --oneline -5`.
- Read `scripts/workspace.conf` and confirm every configured child repository exists as a plain git clone at the workspace root (never a git submodule) and is ignored in `.gitignore`.
- Record child branch/remote state; do not mutate child repos during boot.

### 2.2 Seats and credentials

- Verify the orchestrator model config in `dsh/models/orchestrator.yml` (or your configured orchestrator harness config).
- Verify executor credentials exist (e.g. `jq 'keys' ~/.local/share/opencode/auth.json` without printing secret values).
- Smoke-test the executor once:
  `scripts/opencode-exec.sh --lane smoke --ticket boot-smoke --dir "$PWD" --task-class unknown -- "Reply with exactly: OK"`. It must print `OK`. Clean up `.opencode-exec/boot-smoke/` and branch `opencode/boot-smoke` afterwards.
- Verify `gh auth status` succeeds. If unauthenticated, STOP and ask the human to run `gh auth login` themselves — never ask for or paste a token.

### 2.3 Quota and routing health

- Run `scripts/check-model-routing.sh`. It must print `model routing OK`.
- If using OpenCode Go Plus, run `scripts/quota-meter.sh`. If any window is >= 95%, STOP and report.

### 2.4 Schedule and digest (optional)

- Test `scripts/digest.sh daily --dry-run` and confirm it prints the read-only digest prompt without calling a model.
- Check `crontab -l` (if cron is used) for the daily/weekly digest and `scripts/queue-pump.sh` entries.

### 2.5 Operational state

- Ensure `TICKETS.md` exists (copy header from `TICKETS.example.md` if missing) and `git check-ignore TICKETS.md` succeeds.

## STEP 3 - Verify root AGENTS.md and PLATFORM.md

- Confirm `AGENTS.md` and `PLATFORM.md` match the configured children in `SERVICES.md` and `scripts/workspace.conf`, and that zero unfilled `[FILL: ...]` markers remain in core brain files.

## STEP 4 - Verify CHECKS.md

- Read `CHECKS.md`. Show the current enabled set and ask: "Enable any checks now, and at what cadence?" Default is none.

## STEP 5 - Onboard child repo skills (if not done during SETUP.md)

- Check whether each active child repository has an `AGENTS.md` with a managed skills section. If any child repo still needs skills onboarded, offer to run `.agents/skills/project-skill-picker/SKILL.md` and `.agents/skills/project-agent-skills-onboard/SKILL.md`.

## STEP 6 - Propose the first supervised task

- Propose one small, low-risk first task (e.g. a docs sync or dependency patch check) to validate the brief -> `dispatch-guard.sh` -> executor -> `review` lane -> PR loop end to end. Wait for explicit approval before dispatching.

## CONSTRAINTS

- Allowed writes during boot: root brain drift fixes only (`AGENTS.md`, `PLATFORM.md`, `CHECKS.md`, `ATTENTION.md`).
- Never edit product code or child repos directly during boot.
- End with one concise summary: what was verified, any remaining blockers, and the single next action.
