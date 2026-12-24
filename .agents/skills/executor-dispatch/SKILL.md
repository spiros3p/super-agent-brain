---
name: executor-dispatch
description: >
  Use when an accepted brief is ready for work. Enqueue the ticket, attach
  the branch in the main dir, write the mandate brief, launch
  opencode, enforce reviewer diversity, keep the branch for record.
---

# Skill: executor-dispatch

**Name**: executor-dispatch
**Use when**: a ticket with an accepted brief is ready for work.

## Steps

1. **Pick the builder lane** from `ROUTING.md` lane resolution
   (task-class -> lane -> lane file agent/model). Default is `build` (`opencode-go/muse-ember-1.1`
   high; fallback `nvidia/stepfun-ai/step-5-preview` high; then queue). Read
   `opencode/models/build.json` (or the selected lane file); do not guess.
   Model/agent are lane-derived: local never passes `--model`/`--agent`.
   Narrow exception: remote transport passes the exact lane-file `.model`
   as `--model` (guard requires equality, rejects mismatch/missing with
   exit 64); never pass `--agent`. `scripts/dispatch-guard.sh` enforces both.
   **Lane preflight (hard):** implementation, fixes, config, vendor, docs, CI,
   and platform setup are `build`; design work is `designer` (only `designer`/
   `designer-fallback` may carry `--task-class design`, local-only, writes only
   `design/**` + approved asset briefs, zero code/HTML); tests, test config,
   fixtures, and snapshots are `tester` (only `tester`/`tester-fallback` may
   carry `--task-class test`, local-only, removed from build mapping); research
   is `audits`; review is `review`. Website pipeline: build -> tester -> review
   -> merge; code bug goes to `build`, test stays untouched; suspected test bug
   -> evidence packet -> orchestrator spawns audits-lane second opinion -> only
   audit-confirmed test bugs are edited by `tester` and recorded on ticket/PR.
   Verify the role matches the task-class in `scripts/dispatch-guard.sh` (it
   enforces designer/design and tester/test exclusivity both directions). `architect` (gemini) is only
   for unresolved architecture or a
   build that is actually blocked after a real build attempt. It requires
   `--architect-reason/--flagship-reason "<blocker build cannot solve>"` and
   `--task-class architecture|planning|unknown`; the wrapper rejects it
   without one. Guard is on the resolved model: any `gemini-4-argon` on any
   lane needs the same reason. Planning defaults to `kimi-k3.2-flash` max, so it needs
   no reason flag; without one use `decisions`/`audits` or `planning-fallback`.
   The wrapper rejects a reason
   on non-flagship runs and rejects control characters/newlines. Never use
   architect for build fixes, review fixes, config, vendoring, docs, CI,
   tests, migrations, research, or "this feels important". If quota is
   at/above warning, queue instead. Gate every dispatch first:
   `scripts/dispatch-guard.sh --lane <lane> --ticket <short> --task-class
   <class>` plus dir/remote flags; block on failure.
   Smoke then batch: new scope runs `smoke` first, then the batch with
   `--batch`; the guard requires a `smoke` row for the ticket before batch.
2. **Remote-first preflight**: run `scripts/remote-opencode-exec.sh health`
    twice (2 attempts x 5s; see `.agents/tools/REMOTE_RUNNER.md`). If it
    passes, dispatch the task to the remote runner
    (`run <owner/repo> [ref] --ticket <short> --model
    <lane-file-.model> -- "<brief>"` where `<lane-file-.model>` is the exact
    `.model` value from `opencode/models/<lane>.json`; never invent a model,
    never pass `--agent`); remote sessions have no global cap. Remote allows
    `build`/`build-fallback` plus the read-only `audits`/`architect` lanes
    (`audits`/`architect` run with the `plan` agent; `review`/`planning`/
    `decisions`/`designer`/`tester`/`seo`/`smoke` stay local). Remote `build`/`build-fallback` lanes
    commit+push
    `opencode/<ticket>` and open the dev PR (`--no-push` suppresses); the
    wrapper verifies the pushed SHA. Audits/architect never push. Remote never
    merges or targets `production`. Every remote run carries a mandatory
    main-dir prep (fetch, clean check, safe-attach to `opencode/<ticket>`;
    BLOCKED on dirty | wrong-branch | branch-has-commits).
    Remote review is forbidden: reviews stay local
    (`scripts/opencode-exec.sh --lane review`). Fall back to
    local opencode only on unreachable/auth failure. Never run both as
    priority for one ticket. `scripts/dispatch-guard.sh --remote --repo
    <owner/repo> --model <lane-file-.model>` enforces this before
    dispatch (guard requires the exact lane-file `.model`).
    Local cap below still holds. Local executor is ephemeral `opencode run`;
    `opencode-web` stays STOPPED; `code-server` is not touched by this script
    (status read only).
3. **Queue the ticket + local cap (single-local resource guard)**:
   exactly 1 local executor globally; max 1 active task per repo. Enqueue
   first (`scripts/repo-queue.sh enqueue --repo <name|platform> --ticket
   <short> --lane <lane> --task-class <class> --dir <main-dir>
   --brief "<brief>"`), start when free (`scripts/repo-queue.sh start
   --repo <name|platform> --ticket <short> --pid <pid>` with an explicit
   positive pid; omitted/non-numeric `--pid` dies with exit 64).
   If the repo is busy or 1 local executor runs, the ticket waits in the
   queue; second/third waits until current finishes. Reviews count as
   executors and sort first in the queue. No parallel local runs across
   repos. Watchdog may kill a stalled job at any time; the kill frees its
   slot, then requeue; never start a second. Small VPS instances crash under concurrent local executors.
   Zero worktrees: executors run in the repo main checkout (or the platform
   root for brain tickets) on branch `opencode/<ticket>`. Lane discipline and
   review protocol unchanged. Per-repo enforcement is `repo-queue.sh` plus the
   in-wrapper per-repo flock (same pattern as `local.lock`); the queue is the
   waiting room, the locks are the gates. The cron pump
   (`scripts/queue-pump.sh`) drains queued tickets in review-first order.
4. **Prepare the branch (main dir, no worktrees)**: the target is the repo main
   checkout (or the platform root for brain tickets). The wrapper
   (`scripts/opencode-exec.sh`) fetches origin, requires a clean tree, then
   safe-attaches `opencode/<ticket-short-name>` from the default branch
   (on the right branch proceed; existing branch checks out without moving
   it, never `-B`; missing branch is created from the base). Fetch failure
   or a dirty tree dies before any executor starts. The exact main-dir path
   goes into the brief, plus the sync mandate (fetch, checkout, require
   clean, `npm ci` on manifest change) and return-to-base as the last step.
5. **Write the task brief**:
   - **Mandate header**: ticket ID, origin strength, scope line
     `Scope: <service> <file>` (service + files; frozen at build dispatch,
     builder may only propose a change), policy version (`AUTONOMY.md` commit hash),
     authorization line
     ("human request of YYYY-MM-DD" or "check U2, enabled YYYY-MM-DD").
   - **Context pack**: pointers, not pastes - the service's AGENTS.md, its
     skills listing, relevant `GLOSSARY.md` terms, the exact `BUSINESS.md`
     rules that apply, related ADRs.
   - **Acceptance criteria**: testable statements.
   - **Constraints**: never-list items in scope (if any - flag them), budget,
     "stop at reviewable result".
6. **Launch (local path; remote-first preflight failed)** as a DSH background job:
    first `scripts/executor-mode.sh ensure-local` (stops `opencode-web` via
    `sudo -n supervisorctl stop opencode-web` if running; never starts it;
    never kills `opencode run`), then record the job
    (`scripts/orchestrator-jobs.sh record --job-id <id> --ticket
    <ticket-short-name>`), then
    `scripts/opencode-exec.sh --lane build --ticket <ticket-short-name>
    --dir <main-dir> --task-class build -- "<brief>"`. The wrapper isolates
    opencode state per ticket and runs the built-in `build` agent with `--auto`.
    Track the job id; never block the loop polling it. Do not use `dsh-exec.sh`.
    Do not start `opencode-web`. Never touch `code-server`. Queued tickets
    can also drain via the cron pump (`scripts/queue-pump.sh`); same wrapper,
    same gates.
7. **On delivery**: PR opened against `dev`; branch `opencode/<ticket-short-name>`.
   Use `scripts/pr-create.sh --role build|designer|tester` so the body ends with
   `## Agents & models` (orchestrator, builder, reviewer, ticket, role); the
   footer is fail-closed and audited by `scripts/check-pr-provenance.sh`. The
   PR create step enforces `.opencode-scope.json` path scope via
   `scripts/role-scope.sh`; designer/tester PRs fail closed without a valid
   config; build may not touch `build_forbidden` test paths without an
   audit-confirmed `test-bug` verdict. Merge dev PRs with
   `scripts/pr-merge.sh` (stamps reviewer, refuses `production` base and
   bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`)).
   Send the owner an `ACTION` ticket with the PR URL:
   `scripts/pr-notify.sh <owner/repo> <pr-number> "<context>"`. Context = what
   changed, why, evidence, risk; 2-3 short lines.
8. **Reviewer (local only; remote review forbidden)**: `scripts/opencode-exec.sh --lane review --ticket
   <ticket-short-name> --dir <same main-dir> --task-class review -- "<review brief>"`. The review
   lane uses the read-only `plan` agent: edit and bash are denied, no edits.
   The brief starts with the anchored `Scope: <service> <file>` line and the frozen
   acceptance criteria from the build dispatch brief (orchestrator-authored, frozen at
   dispatch; builder may only propose a change). It must carry the actual `git diff` text and
   the files to read; the reviewer cannot run `git diff`, so a PR pointer alone is useless.
   `scripts/opencode-exec.sh` refuses a review-lane brief without that anchored `Scope:` line.
   Required reviewer output: `Spec:` restated, existing finding groups, mandatory
   `Out of scope:` and `Regressions:` sections (`none` or item with `file:line`, why, and
   rollback hunk), and verdict line with `Scope: in-scope | out-of-scope (N)`. Out-of-scope
   changes and uncaught regressions are Must fix by default. The orchestrator decides rollback
   (revert offending hunks only; whole PR only when its core purpose is out of scope), posts
   the reviewer's `Scope:`/`Out of scope:`/`Regressions:` lines verbatim as one PR comment,
   and adds `Scope override: <reason>` when it overrides. Reviewer is always the external `review` lane
   (then `review-fallback` chain); never `build`/`muse`, never `architect`,
   never a review-fix run. The model must be a different family (`ADR-005`);
   skip a rung that would match the builder's family. Findings go to `build`
   as fix work; re-review only if structural. Every open PR enters `review`
   before new `build` work. If review is killed, retry the review
   lane/fallback chain, then BLOCKED; do not substitute a builder. CI green required.
9. **Dev deploy (L2-dev)**: after CI green, all gates in `AUTONOMY.md`, and a
   `RISK-LOG.md` line, merge the PR to `dev` with `scripts/pr-merge.sh` (stamps
   Reviewer, refuses `production` base and bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`)). Wait
   for the dev deploy, verify
   the URL or flow, send a `REVIEW` ticket with exact test steps, then release
   the repo lock.
10. **On failure**: classify passing (network/quota/infra -> retry up to 3
   times with backoff) vs logic (never auto-retried - report and park).
   opencode retries only the same route; re-dispatch the next lane file
   (`review-fallback`, `build-fallback`, ...) manually.
11. **Cleanup**: after terminal state/merge run
    `scripts/executor-mode.sh stop-local` (refuses when an `opencode run` is
    active; no force kill). Then remove `.opencode-exec/<ticket>/` and finish
    the queue row (`scripts/repo-queue.sh finish`). Keep the branch for
    record. No worktrees exist to delete.

## Release-prep brief template (incident 2026-11-20)

Release prep (CHANGELOG.md, package.json/package-lock.json version bump,
docs/RELEASE_RUNBOOK.md content) is task work. Always dispatch `build` with
`--task-class config`, even when commit/tag/push is authorized. Orchestrator
only gates/proposes/approves/dispatches/verifies/transports.

Brief:

```text
Mandate: ticket <short>, human request of YYYY-MM-DD, scope <repo> release
<version>, policy AUTONOMY.md @ <hash>. Ticket is release-<repo-slug>-v<version
without v> (e.g. release-web-app-v0.15.0): exact match required. Repo-slug is
the git-common-dir parent basename (main-dir aware). Dispatch log has no repo
column, so the versioned exact ticket is the scope mechanism; the guard requires
an exact build row for it and rejects substring matches.
Main dir: <repo-main-dir> (branch opencode/<short> from dev).
Task: write CHANGELOG.md entry for <version>, bump package.json and
package-lock.json to <version without v>, update docs/RELEASE_RUNBOOK.md.
Touch only CHANGELOG.md, package.json, package-lock.json,
docs/RELEASE_RUNBOOK.md.
Transport split: owner authorization covers transport, never content. Executor
commits on branch opencode/<short> only; never tags, never pushes.
Orchestrator transports (merge/tag/push) after approval and guard pass.
Acceptance: <platform-root>/scripts/release-guard.sh <version> <short> passes
from the repo toplevel; git diff --check clean; package.json and
package-lock.json root version == <version without v>; CHANGELOG.md has a ##
heading for <version without v>.
Stop at reviewable result on the branch. No tag/push; orchestrator transports.
Review: PR enters the review lane (review, --task-class review) before any new
build work; findings go back to build as fix work.
```

Pre-transport gate: run `<platform-root>/scripts/release-guard.sh <version>
<ticket>` from the repo toplevel (absolute platform path; never a repo-local
copy). Ticket must equal release-<repo-slug>-v<version> with an exact build
row. Block on failure; fix via `build`, never direct edit.

## Guardrails

- The orchestrator never writes product code or fixes tests directly; it
  dispatches an executor for every task and reviews the result.
- The orchestrator never edits feature code; it briefs, dispatches, delivers,
  records.
- Exactly 1 local executor globally; max 1 active task per repo. Remote runner
  is priority when `health` passes after 2 attempts x 5s (no global cap on
  remote sessions; remote allows build plus read-only audits/architect); fallback only on
  unreachable/auth
  failure; never both as priority for one ticket. Website forks: designer/
  tester lanes are local-only; one ticket per stage; scaffold current stage
  only after owner-approved demand spec + stage roadmap; stage ends with
  preview deploy + approval evidence on the stage ticket. Zero worktrees:
  executors run in the repo main checkout on branch `opencode/<ticket>`. Serial local
  only, no parallel local runs; reviews count as executors;
  second/third waits (queue via `scripts/repo-queue.sh`; in-wrapper per-repo
  flock enforces). Watchdog may kill a stalled job at any time; the kill
  frees its slot, then requeue; never start a second local. Local executor is
  ephemeral `opencode run`; `opencode-web` stays STOPPED (never start);
  `code-server` is not touched by this script (status read only). `status`/`ensure-local`/
  `stop-local` via `scripts/executor-mode.sh`.
- Production is never part of this skill. A production PR needs an explicit
  owner request and the owner merges.
- Release prep never runs as a direct orchestrator edit, even when
  commit/tag/push is authorized. Dispatch `build` on ticket
  `release-<repo-slug>-v<version>`; verify with
  `<platform-root>/scripts/release-guard.sh <version> <ticket>` before
  transport. Executor commits on the branch only, never tags/pushes.
- On restart mid-ticket, the executor gets a recovery note: check the
  directory, git history, and PR state BEFORE repeating any action.
