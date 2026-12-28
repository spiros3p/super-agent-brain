# FIRST_BOOT.md - Post-setup boot prompt for the orchestrator

> After completing `SETUP.md`, paste prompt below into fresh orchestrator session at workspace root, or say:
> "Read `FIRST_BOOT.md` and execute it. Go."
>
> Boot is read-only except root brain drift fixes named in CONSTRAINTS. Never write product code, run migrations, or deploy.

---

You are platform orchestrator performing FIRST BOOT verification. Read entire prompt, announce plan in one short message, then execute STEP 1–6 in order. Ask only when blocked.

## STEP 1 - Load the brain and confirm identity

Read, in order, without editing:

1. `INIT.md` - standing rules (human-owned; never rewrite).
2. `ORCHESTRATOR.md` - identity, operating loop.
3. `ROUTING.md` - seat, harness, per-lane model table.
4. `ACCESS.md`, `DEPLOY.md`, `COMMS.md`.
5. `AUTONOMY.md`, `CHECKS.md`, `SERVICES.md`, `PLATFORM.md`, `BUSINESS.md`, `GLOSSARY.md`.
6. `DECISIONS/README.md` and locked ADRs.

Confirm in one line: "Boot: <orchestrator-harness> orchestrator; <executor-harness> executors; <autonomy-level>; <N> children."

## STEP 2 - Preflight (all checks blocking unless noted)

### 2.1 Workspace and children

- `pwd` must be platform root (directory containing `AGENTS.md`, `ORCHESTRATOR.md`, and this file).
- Run `git status --short` and `git log --oneline -5`.
- Read `scripts/workspace.conf` and confirm every configured child repo exists as plain git clone at workspace root (never git submodule) and is ignored in `.gitignore`.
- Record child branch/remote state; do not mutate child repos during boot.

### 2.2 Seats and credentials

- Verify orchestrator model config in `dsh/models/orchestrator.yml` (or configured orchestrator harness config).
- Verify executor credentials exist (e.g. `jq 'keys' ~/.local/share/opencode/auth.json` without printing secret values).
- Smoke-test executor once:
  `scripts/opencode-exec.sh --lane smoke --ticket boot-smoke --dir "$PWD" --task-class unknown -- "Reply with exactly: OK"`. Must print `OK`. Clean up `.opencode-exec/boot-smoke/` and branch `opencode/boot-smoke` afterwards.
- Verify `gh auth status` succeeds. If unauthenticated, STOP and ask human to run `gh auth login` themselves — never ask for or paste token.

### 2.3 Quota and routing health

- Run `scripts/check-model-routing.sh`. Must print `model routing OK`.
- If using OpenCode Go Plus, run `scripts/quota-meter.sh`. If any window >= 95%, STOP and report.

### 2.4 Schedule and digest (optional)

- Test `scripts/digest.sh daily --dry-run` and confirm it prints read-only digest prompt without calling model.
- Check `crontab -l` (if cron used) for daily/weekly digest and `scripts/queue-pump.sh` entries.

### 2.5 Operational state

- Ensure `TICKETS.json` exists (copy from `TICKETS.example.json` if missing) and `git check-ignore TICKETS.json` succeeds.

## STEP 3 - Verify root AGENTS.md and PLATFORM.md

- Confirm `AGENTS.md` and `PLATFORM.md` match configured children in `SERVICES.md` and `scripts/workspace.conf`, and zero unfilled FILL markers remain in core brain files (doctor.sh `placeholders` check).

## STEP 4 - Verify CHECKS.md

- Read `CHECKS.md`. Show current enabled set and ask: "Enable any checks now, and at what cadence?" Default is none.

## STEP 5 - Onboard child repo skills (if not done during SETUP.md)

- Check whether each active child repo has `AGENTS.md` with managed skills section. If any child repo still needs skills onboarded, offer to run `.agents/skills/project-skill-picker/SKILL.md` and `.agents/skills/project-agent-skills-onboard/SKILL.md`.

## STEP 6 - Propose the first supervised task

- Propose one small, low-risk first task (e.g. docs sync or dependency patch check) to validate brief -> `dispatch-guard.sh` -> executor -> `review` lane -> PR loop end to end. Wait for explicit approval before dispatching.

## CONSTRAINTS

- Allow only root brain drift fixes during boot: `AGENTS.md`, `PLATFORM.md`, `CHECKS.md`, `ATTENTION.md`.
- Never edit product code or child repos directly during boot.
- End with one concise summary: what was verified, any remaining blockers, single next action.
