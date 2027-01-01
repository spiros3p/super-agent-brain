---
name: executor-dispatch
description: >
  Use when an accepted brief is ready for work. Register the repo, queue
  the task with the sabo runner, read status/log, keep the branch until
  merge, then owner-gated prune per RB-007.
---

# Skill: executor-dispatch

**Name**: executor-dispatch
**Use when**: a ticket with an accepted brief is ready for work.

Runner = `scripts/sabo.py` via the `scripts/sabo` shim (v1 steps 9a/9b;
bash queue/wrapper deleted). One `sabo.toml` + SQLite state DB. Worker =
foreground loop (`sabo worker`, 5s poll, container entrypoint); per-repo
lock is the only concurrency limit (no global cap, ADR-015). Zero
worktrees: main checkout on `opencode/<task-id>`.

## Steps

1. **Pick the lane** from `ROUTING.md` §Lane resolution (task-class ->
   lane -> lane file agent/model); read `opencode/models/build.json`
   (or the selected lane file), never guess. Models live in
   `sabo.toml` `[lanes]` (build/review/plan/build_fallback); the runner
   spawns `opencode` (build agent; read-only `plan` agent for review).
   No script guard: lane/quota preflight is orchestrator judgment +
   ROUTING rules, not a script gate. If quota is stale/at warning,
   queue later.
2. **Register once**: `sabo init [--dir <ws>]` scaffolds `sabo.toml` +
   state DB (refuses overwrite without `--force`); `sabo add <repo>`
   registers a repo (verify cmd auto-detected or `--verify "<cmd>"`).
3. **Queue**: `sabo run <repo> "<task text>"` (add `--no-review` only
   for trivial tasks). Task waits `queued` while its repo lock is held
   — never fails blocked. Start/keep the worker: `sabo worker`
   (foreground; `--once` for a single drain).
4. **Write the task brief** as the run task text:
   - **Mandate header**: ticket ID, origin strength, scope line
     (format/freeze: `REVIEW.md` §Scoped review), policy version
     (`AUTONOMY.md` commit hash), authorization line ("human request of
     YYYY-MM-DD" or "check U2, enabled YYYY-MM-DD").
   - **Context pack**: pointers, not pastes — service AGENTS.md, its
     skills listing, `BUSINESS.md` §Vocabulary terms + applicable
     rules, related ADRs.
   - **Acceptance criteria**: testable statements.
   - **Constraints**: never-list items in scope (flag them), budget.
     Executor never commits/pushes/tags; the runner scans, commits,
     pushes, opens the PR post-session.
   - **Oversized context**: trim evidence/raw context; never condense
     the mandate header or acceptance criteria.
5. **Track**: `sabo status`, `sabo log <id>` (evidence: spawn output,
   verify/review verdicts, pushed SHA, PR URL). Result line =
   `verify=/review=/pushed=/pr=`; no verify cmd = `unverified`, never
   `done`. Retry: `sabo retry <id> ["extra instruction"]` (same
   branch/session).
6. **Review (automatic, in-pipeline)**: after verify passes + local
   commit, the runner spawns the review lane (`plan` agent, ephemeral
   session, shell/edit/grep denied incl. web tools). Diff =
   merge-base..head (cap 61440 bytes); verdict = last non-empty line
   only (`SABO_RESULT status=approved|rejected`); a mutated tree during
   review (porcelain + tracked-diff digest) = `unverified`. Rejected ->
   findings go back to the build session (max 2 repair rounds) ->
   re-verify -> re-review. Reviewer diversity: review model differs
   from build model (`sabo.toml` `[lanes]`, `REVIEW.md` §Reviewer
   selection).
7. **Delivery**: runner pushes `opencode/<id>` and opens the PR
   (local-only repos: `done` + `local_only=1`, no PR). **Owner merges**
   (PR-only through v1; no auto-merge). Send the owner the PR URL +
   2-3 lines (what changed, why, evidence, risk) via your normal
   ticket channel; runner `notify_url` (sabo.toml `[worker]`) is the
   post-v1 seam.
8. **On failure**: `sabo log <id>` shows the reason. Transient
   (network/quota/infra/provider): `sabo retry <id>` (provider failures
   auto-retry once on `build_fallback`). Logic failures: fix the brief,
   retry; never hand-edit the executor's tree mid-run.
9. **Cleanup**: runner restores the base branch + cleans the tree on
   every path (stash/patch/quarantine preserved in run evidence).
   Session dirs GC after 7 days. Keep the branch until merge, then
   owner-gated prune per RB-007 (`RUNBOOKS.md`).

## Release-prep brief template (incident 2026-11-20)

Release prep (CHANGELOG.md, package.json/package-lock.json bump,
docs/RELEASE_RUNBOOK.md) is task work dispatched as a normal run.

```text
Mandate: ticket <id>, human request of YYYY-MM-DD, scope <repo> release
<version>, policy AUTONOMY.md @ <hash>.
Task: write CHANGELOG.md entry for <version>, bump package.json and
package-lock.json to <version without v>, update docs/RELEASE_RUNBOOK.md.
Touch only CHANGELOG.md, package.json, package-lock.json,
docs/RELEASE_RUNBOOK.md.
Transport split: executor never stages/commits/pushes/tags; the runner
scans/commits/pushes/opens the PR post-session. Owner merges; transport
(merge/tag/push) after owner approval + checks pass.
Acceptance: verify cmd passes; git diff --check clean; versions match;
CHANGELOG.md has a ## heading for <version>.
```

## Guardrails

- Orchestrator never writes product code or fixes tests directly —
  dispatches an executor for every task (`AGENTS.md` §Hard rules).
- Per-repo lock only (no global cap, ADR-015), zero worktrees, stage
  gates: `AGENTS.md` §Website forks (gate) + `ROUTING.md` §Lane
  resolution.
- Production: `AGENTS.md` §Hard rules (owner request in main chat;
  owner merges).
- On restart mid-ticket, the executor gets a recovery note: check the
  directory, git history, and PR state BEFORE repeating any action.
