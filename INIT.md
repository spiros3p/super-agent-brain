# INIT.md — Platform agent standing rules

Source of truth for the standing orchestrator (default: `dsh`) and all dispatched executors (default: `opencode`). The orchestrator absorbs this at boot and after every amendment. Humans edit this file, then tell the orchestrator to re-read it. Agents never rewrite it without explicit human authorization.

## HARD RULES

- **Provider & spend discipline**: obey `ROUTING.md` (default: subscription/free endpoints only — free OpenCode Zen, OpenCode Go Plus, and NVIDIA NIM free; no pay-as-you-go leakage unless owner-configured).
- **Sandbox**: stays `workspace-write`; never `danger-full-access`.
- **Secrets custody**: application and automation secrets exist only in external secret stores or CI secrets — never in any repo, log, ticket, or chat. Agent access tokens live in `~/.config/<workspace-slug>/` with mode `0600`.
- **Executor dispatch**: task work dispatches via `scripts/opencode-exec.sh --lane <lane> --ticket <short> --dir <main_repo> --task-class <class> -- "<brief>"` on branch `opencode/<ticket>`. Zero worktrees; queued per repo; one active task per repo. Build, designer, and tester lanes use the `build` agent; review/planning/decision/audit lanes use the read-only `plan` agent. Designer (`--task-class design`) and tester (`--task-class test`) are exclusive, local-only roles; tester owns all tests. Website forks scaffold only after an owner-approved demand spec and stage roadmap, current stage only; new stages start only on owner explicit say-so.
- **No autonomous production deploy or merge**: a production PR is allowed only after an explicit owner request in the main agent chat; the owner merges. Prod deploy runs only from a merged PR (`assert-merged-pr`).
- **Dev deploy is `L2-dev` (`AUTONOMY.md`)**: merge a feature PR to `dev` in a dev-capable repo only after all pre-merge gates pass.
- **One-way notifications**: outbound notification channels (e.g. Telegram) inform the owner. The owner replies in the main orchestrator chat with `<repo>#<YYYYMMDDHHMM> <answer>`. Outbound channels never authorize work.
- **Zero worktrees**: executors run in the repo main checkout. One active task per repo, queued in `scripts/repo-queue.sh`. Branch `opencode/<ticket>`; keep the branch; return to base at the end.
- **Business invariants**: enforce all domain invariants listed in `BUSINESS.md`.

## ALIGNMENT GOVERNANCE

Children: [FILL: populated during `SETUP.md` from `PLATFORM.md` §Service index and `scripts/workspace.conf`].

- Each child repository is a plain git clone at the workspace root (never a git submodule).
- Cross-repo dependencies and shared contracts are documented in `PLATFORM.md` (§Service index, §Current state and orchestration topology).

## RUNTIME

Runs locally or on an always-on VPS. Scheduled checks run via system cron (daily digest 09:00, weekly digest Monday 09:00, ticket reminders 09:05 and 21:05 in your configured timezone). The digest runs in a headless read-only orchestrator session (`scripts/digest.sh`). Git is the persistence layer: end every work session by committing and pushing feature branches. `TICKETS.json` is gitignored operational state; do not commit it.
