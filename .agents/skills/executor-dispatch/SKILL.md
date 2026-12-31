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
   `scripts/dispatch-guard.sh` enforces both.
   **Lane preflight (hard):** task-class -> lane map, designer/tester exclusivity,
   pipeline, architect/planning reason rules: `ROUTING.md` §Lane resolution
   (authoritative; `scripts/dispatch-guard.sh` enforces both directions, rejects
   reason on non-flagship runs and control characters/newlines). Suspected test
   bug: evidence packet -> orchestrator spawns audits-lane second opinion ->
   only audit-confirmed test bugs edited by `tester`, recorded on ticket/PR
   (`REVIEW.md` §Role scope gate). If quota at/above warning, queue instead.
   Gate every dispatch first:
   `scripts/dispatch-guard.sh --lane <lane> --ticket <short> --task-class
   <class>` plus `--dir <main-dir>`; block on failure.
   Smoke then batch: new scope runs `smoke` first, then the batch with
   `--batch`; the guard requires a `smoke` row for the ticket before batch.
2. **Dispatch local-only**: guard first:
   `scripts/dispatch-guard.sh --lane <lane> --ticket <short> --task-class
   <class> --dir <main-dir>`; block on failure. Model/agent are
   lane-derived: local never passes `--model`/`--agent` (guard rejects,
   exit 64). HIGH-risk briefs require a verified `--owner-confirmation`
   GitHub reference (free text refused): a comment/issue authored
   personally by the configured owner (`OWNER_CONFIRM_USER` in
   `scripts/workspace.conf`, exact case-sensitive login; unset refuses
   fail-closed) containing the exact phrase
   `SABO-APPROVE ticket=<ticket> brief-sha256=<hex> head=<40hex>`
   (ADR-017: head-less phrases refuse): hex = sha256 over the brief
   text with trailing newlines removed (orchestrator:
   `printf '%s' "$(cat brief-file)" | sha256sum`; computed before
   dispatch, same brief string passed after `--`), and
   head = `git -C <main-dir> rev-parse HEAD` at dispatch time —
   derive it the same way before asking for the comment; a moved
   head stales the approval. One comment authorizes exactly one
   dispatch: the wrapper consumes it pre-spawn into
   `approvals.tsv` (replay refuses). The owner must post that
   comment personally — agent-posted comments never satisfy, and
   the orchestrator must never post as the owner. Reviews stay local.
   Per-repo rule (step 3) still holds.
3. **Queue the ticket (per-repo parallelism)**:
   no global cap (`DECISIONS/ADR-015-local-only-execution.md`); max 1 active
   task per repo, parallel across repos. Enqueue
   first (`scripts/repo-queue.sh enqueue --repo <name|platform> --ticket
   <short> --lane <lane> --task-class <class> --dir <main-dir>
   --brief "<brief>"`), start when free (`scripts/repo-queue.sh start
   --repo <name|platform> --ticket <short> --pid <pid>` with an explicit
   positive pid; omitted/non-numeric `--pid` dies with exit 64).
   If the repo is busy, the ticket waits in the queue; second/third waits
   until the repo frees. Reviews count as executors and sort first in the
   queue. No parallel local runs within one repo; parallel across repos
   uncapped.
   Watchdog may kill a stalled job at any time; the kill frees the repo
   lock, then requeue; never start a second run in the same repo.
   Zero worktrees: main checkout (or platform root) on `opencode/<ticket>`.
   Lane/review rules unchanged (`ROUTING.md`, `REVIEW.md`). Enforcement: `repo-queue.sh` + in-wrapper per-repo flock (`repo-<slug>.lock`). The cron pump
   (`scripts/queue-pump.sh`, singleton + batch barrier) drains queued
   tickets in review-first order.
4. **Prepare the branch (main dir, no worktrees)**: target = repo main checkout (platform root for brain tickets) on `opencode/<ticket>`.
   Wrapper (`scripts/opencode-exec.sh` usage Notes ll.85-88; fail-closed/recorded-base ll.664-703; `npm ci` footer ll.766-768): fetch, clean check, safe-attach never `-B`, fail-closed base, return-to-base. Diff >3000 lines needs `--allow-large-diff` (`scripts/dispatch-guard.sh` usage l.59, guard ll.194-221). Brief carries exact main-dir path + sync mandate + return-to-base last.
5. **Write the task brief**:
   - **Mandate header**: ticket ID, origin strength, scope line (format/freeze:
     `REVIEW.md` §Scoped review), policy version (`AUTONOMY.md` commit hash),
     authorization line
     ("human request of YYYY-MM-DD" or "check U2, enabled YYYY-MM-DD").
   - **Context pack**: pointers, not pastes - the service's AGENTS.md, its
     skills listing, relevant `BUSINESS.md` §Vocabulary terms, the exact `BUSINESS.md`
     rules that apply, related ADRs.
   - **Acceptance criteria**: testable statements.
   - **Constraints**: never-list items in scope (if any - flag them), budget,
     leave changes uncommitted (wrapper stages/scans/commits/pushes post-session; model never commits/pushes/tags).
   - **Oversized context**: trim evidence/raw context to fit and write the summary to `.opencode-exec/runs/<queue_slug(repo)>__<ticket>/context.md` for the next dispatch to read.
   - **Never condense** the mandate header or acceptance criteria; condense evidence/raw context only.
6. **Launch (local)** as a DSH background job:
    pump path: `scripts/executor-mode.sh ensure-local` runs once per drain
    before any spawn (stops `opencode-web` via the supervisor command
    configured in `scripts/workspace.conf` (`SUPERVISOR_CMD`, default plain
    `supervisorctl` via PATH) if running; never starts it; never kills
    `opencode run`) — pump-owned, not per-ticket; direct launch: run
    `ensure-local` once before spawn. Then record the job
    (`scripts/orchestrator-jobs.sh record --job-id <id> --ticket
    <ticket-short-name>`), then
    `scripts/opencode-exec.sh --lane build --ticket <ticket-short-name>
    --dir <main-dir> --task-class build -- "<brief>"`. The wrapper isolates
    per-ticket state (logs/transcripts/capture/last-run) per ticket but runs a
    persistent opencode session per (repo x role) for non-review lanes:
    deterministic `ses_<queue_slug(repo)>_<role>` id (role = lane minus
    `-fallback`, so `build-fallback` continues the build session), model
    state under `.opencode-exec/sessions/<queue_slug(repo)>__<role>/`
    (0700, auth symlink refreshed per dispatch); smoke stays ephemeral;
    review lanes are ephemeral per-run since P2-2 (fresh
    `review-sessions/` dir + unique id per dispatch, `--session-id`
    refused, last-run `session=ephemeral`); an explicit `--session-id`
    wins over the generated id on persistent lanes; last-run records
    `session=ses_... created` vs `continued` for the generated id
    (explicit records `session=<id> explicit` only) — delete the role
    dir to reset (next dispatch recreates it).
    It runs the built-in `build` agent with `--auto`.
    Track the job id; never block the loop polling it. Do not use `dsh-exec.sh`.
    Do not start `opencode-web`. Never touch `code-server`. Queued tickets
    can also drain via the cron pump (`scripts/queue-pump.sh`); same wrapper,
    same gates.
7. **On delivery**: PR against `dev` via `scripts/pr-create.sh --role
   build|designer|tester` on branch `opencode/<ticket-short-name>` (footer +
   role scope gate: `REVIEW.md` §Provenance footer + §Role scope gate). Merge
   dev PRs with `scripts/pr-merge.sh` (same REVIEW sections).
   Send the owner an `ACTION` ticket with the PR URL:
   `scripts/pr-notify.sh <owner/repo> <pr-number> "<context>"`. Context = what
   changed, why, evidence, risk; 2-3 short lines.
8. **Reviewer (local only)**: `scripts/opencode-exec.sh --lane review --ticket
   <ticket-short-name> --dir <same main-dir> --task-class review -- "<review brief>"`. The review
   lane uses the read-only `plan` agent: edit and bash are denied, no edits.
    Review sessions are ephemeral per-run (P2-2, ADR-015 addendum
    2026-12-31): every review dispatch gets a fresh session id, fresh
    model-state dir and fresh DB, so two tickets/commits never share
    review context; `--session-id` is refused on review lanes.
   Brief: anchored `Scope:` line + frozen acceptance criteria per
   `REVIEW.md` §Scoped review; must carry actual `git diff` text + files to
   read (reviewer cannot run `git diff`; PR pointer alone useless). Output
   contract: `.agents/skills/ponytail-review/SKILL.md` §4. Verdict marker
   is machine-read (S2): the brief must include the exact reviewed HEAD
   (40-hex) plus the marker format instruction, and the review MUST end
   output with exactly
   `SABO_RESULT status=approved head=<40hex>` or
   `SABO_RESULT status=rejected head=<40hex>` as the LAST non-empty line
   (nothing after it; head = that exact 40-hex HEAD from the brief),
   preceded immediately by the SABO_FILES block (`SABO_FILES <n>` +
   exactly n `SABO_FILE <repo-relative-path>` lines for the diff the
   brief carries; wrapper set-validates it against the recorded-base
   diff at outcome-write, files-missing/files-count/files-mismatch →
   unverified rc1) — `scripts/opencode-exec.sh`
   tees capture to `review-output.txt` and refuses to record an outcome
   (FAIL, rc 1) on missing/malformed/mismatched marker, records
   `rejected` (rc 0 + WARN, merge refused) on a rejected verdict. Reviewer: external
   chain, different family, skip matching rung (`REVIEW.md` §Reviewer
   selection). Findings → `build` fix work; re-review only if structural. If
   review killed: retry chain, then BLOCKED; never substitute builder. CI green.
9. **Dev deploy (L2-dev)**: after CI green, `AUTONOMY.md` gates, and a
   `RISK-LOG.md` line, merge to `dev` (`scripts/pr-merge.sh` per `REVIEW.md`
   §Provenance footer). Verify dev deploy URL/flow, send `REVIEW` ticket with
   exact test steps, release repo lock.
10. **On failure**: classify passing (network/quota/infra -> retry up to 3
   times with backoff) vs logic (never auto-retried - report and park).
   opencode retries only the same route; re-dispatch the next lane file
   (`review-fallback`, `build-fallback`, ...) manually.
11. **Cleanup**: pump path: `scripts/executor-mode.sh stop-local` runs
    once after the final barrier (pump-owned, not per-ticket); direct
    launch: after terminal state/merge run it once (refuses when an
    `opencode run` is active; no force kill). Then remove `.opencode-exec/runs/<queue_slug(repo)>__<ticket>/` and finish
    the queue row (`scripts/repo-queue.sh finish`). Keep the branch for
    record. No worktrees exist to delete.

## Release-prep brief template (incident 2026-11-20)

Release prep (CHANGELOG.md, package.json/package-lock.json version bump,
docs/RELEASE_RUNBOOK.md content) is task work. Always dispatch `build` with
`--task-class config`, even when transport is authorized. Orchestrator
only gates/proposes/approves/dispatches/verifies/transports: the executor
leaves changes UNCOMMITTED; the wrapper stages/scans/commits/pushes
post-session; the executor never tags.

Brief:

```text
Mandate: ticket <short>, human request of YYYY-MM-DD, scope <repo> release
<version>, policy AUTONOMY.md @ <hash>. Ticket is release-<repo-slug>-v<version
without v> (e.g. release-web-app-v0.15.0): exact match required. Repo-slug = git-common-dir parent basename. Versioned exact ticket is the scope mechanism (dispatch log has no repo column; guard requires exact build row, rejects substrings).
Main dir: <repo-main-dir> (branch opencode/<short> from dev).
Task: write CHANGELOG.md entry for <version>, bump package.json and
package-lock.json to <version without v>, update docs/RELEASE_RUNBOOK.md.
Touch only CHANGELOG.md, package.json, package-lock.json,
docs/RELEASE_RUNBOOK.md.
Transport split: owner authorization covers transport, never content. Executor
leaves changes UNCOMMITTED on branch opencode/<short> (never stage/commit/push;
never tag): the wrapper stages/scans/commits/pushes post-session.
Orchestrator merges/transports the release (merge/tag/push) after approval
and guard pass.
Acceptance: <platform-root>/scripts/release-guard.sh <version> <short> passes
from the repo toplevel; git diff --check clean; package.json and
package-lock.json root version == <version without v>; CHANGELOG.md has a ##
heading for <version without v>.
Leave changes uncommitted for the wrapper to stage/scan/commit/push post-session. Never tag; orchestrator merges/transports the release after approval.
Review: PR enters the review lane (review, --task-class review) before any new
build work; findings go back to build as fix work.
```

Pre-transport gate: run `<platform-root>/scripts/release-guard.sh <version>
<ticket>` from the repo toplevel (absolute platform path; never a repo-local
copy). Ticket must equal release-<repo-slug>-v<version> with an exact build
row. Block on failure; fix via `build`, never direct edit.

## Guardrails

- Orchestrator never writes product code or fixes tests directly — dispatches an executor for every task (`AGENTS.md` §Hard rules).
- Per-repo rule (no global cap, ADR-015), zero worktrees, stage gates: steps 2–3 above + `AGENTS.md` §Website forks (gate) + `ROUTING.md` §Lane resolution. Watchdog may kill a stalled job anytime; kill frees the repo lock, then requeue; never start a second run in the same repo. `status`/`ensure-local`/`stop-local` via `scripts/executor-mode.sh`: pump-owned once per drain (steps 6/11), not per-ticket.
- Production: `AGENTS.md` §Hard rules (owner request in main chat; owner merges).
- Release prep: template section below (dispatch `build`, never direct edit; transport after guard pass).
- On restart mid-ticket, the executor gets a recovery note: check the
  directory, git history, and PR state BEFORE repeating any action.
