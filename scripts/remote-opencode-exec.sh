#!/usr/bin/env bash
# Remote opencode runner delegation. Runner holds its own GITHUB_TOKEN.
# This script never sends ours and never prints the runner password.
# Contract (runner API v2):
#   POST /api/session {location:{directory}} (no title, no model)
#   After EVERY create: POST /api/session/{id}/model {model:{providerID,id,variant?}}
#     (variant omitted when empty), POST /api/session/{id}/agent {agent:build|plan},
#     then POST /api/session/{id}/prompt {text} (lane header + task; flat, no wrapper).
#   POST /api/experimental/session/{id}/wait (fast-path hint, body {}); always poll
#     GET /api/session/{id}/message?order=desc&limit=10 afterwards
#   GET  /api/session/{id}/message?order=desc&limit=10
#   Poll loop also checks GET /api/session/{id}/permission and /form
#     (data arrays); any pending id aborts nonzero printing session + request ids.
#     Replies (manual): POST .../permission/{id}/reply {decision:once|always|reject};
#     POST .../form/{id}/reply {answer:{...}} or DELETE .../form/{id}?message=...
#   GET  /api/vcs/diff?location[directory]=<dir>&mode=working (URL-encoded);
#     concat data[].patch for the unified diff for git apply. V1 /vcs/diff,
#     /vcs/diff/raw, mode=git, and /question are gone.
# Required model (--model providerID/id or OPENCODE_RUNNER_MODEL):
#   POST /api/session/{id}/model {model:{providerID,id,variant?}} after each session
#   create (fetch session and run session). Missing model exits 64.
#   Variant: --variant flag wins, then OPENCODE_RUNNER_VARIANT, then the lane
#   file .variant (run only; fetch has no lane). Empty variant is omitted.
#   Session create never carries a model field. No runner default.
# Agent: build lanes use agent build, audits/architect lanes use agent plan
#   (read-only: the runner's plan agent denies edit/bash); fetch and prep
#   sessions use build. POST /api/session/{id}/agent after the model POST,
#   before the prompt.
# Lanes: remote runs build/build-fallback plus the read-only audits/architect
#   lanes (and fallbacks) with the plan agent; review/planning/decisions
#   (and fallbacks) exit 64. Model allowlist mirrors opencode-exec.sh.
# Main-dir flow (ADR-009, zero worktrees): the remote build runs in the repo
#   main checkout on branch opencode/<ticket>. Every run first fetches, then
#   runs a mandatory main-dir prep (fetch, derive BASE on the runner,
#   recorded-base refusal, clean check, re-run-aware branch check (clean
#   branch already on origin with recorded base may proceed), return to
#   BASE when clean, safe-attach to opencode/<ticket> from
#   <ref or derived base>; blocked marker on dirty | wrong-base | unpushed-commits
#   | wrong-branch (BASE checkout fails)), then builds.
#   Build lanes (build/build-fallback) then run a finish session in the
#   same clone whose prompt NEVER asks the model to stage/commit/push
#   (audit-p0 G7): the model leaves changes uncommitted and ends with a
#   SABO_RESULT done marker (sha optional, ignored if present). The
#   wrapper then runs the scripted-commit helper itself in the local
#   clone (stage, credential-scan, commit "<lane>(<ticket>): sabo
#   dispatch", push), verifies the PUSHED sha equals
#   refs/heads/opencode/<ticket> on the remote, and opens (or reuses)
#   the dev PR via scripts/pr-create.sh. --no-push suppresses
#   finish+push+PR. Audits/architect stay read-only and never push.
#   Prep + build prompts never invent scope.
#   Never merge, never tag, never base=production.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
# shellcheck source=owner-confirm.sh
. "$SCRIPT_DIR/owner-confirm.sh"
# shellcheck source=scripted-commit.sh
. "$SCRIPT_DIR/scripted-commit.sh"
# shellcheck source=env-lib.sh
. "$SCRIPT_DIR/env-lib.sh"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
# shellcheck disable=SC2034 # consumed by the sourced remote-* libs
ROOT="${OPENCODE_EXEC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

# Sourced libraries (audit-p0 B6 split; same shell process - lock FDs,
# globals and helpers resolve across libs exactly as in the single file):
#   remote-api.sh          config/URL gate, auth/curl transport, session
#                          create/poll/wait/interrupt, permission/form
#                          gates + replies, marker parsing, lock/slot helpers
#   remote-payload.sh      prompt gates, body builders + session-setup
#                          senders, reply-text parsing, lane/model/variant
#                          resolution, dispatch-log/last-run/transcript state
#   remote-push.sh         finish-session push flow + cmd_run
#   remote-maintenance.sh  fetch-repo, main-dir prep, review-handoff,
#                          health/fetch commands
# shellcheck source=remote-api.sh
. "$SCRIPT_DIR/remote-api.sh"
# shellcheck source=remote-payload.sh
. "$SCRIPT_DIR/remote-payload.sh"
# shellcheck source=remote-push.sh
. "$SCRIPT_DIR/remote-push.sh"
# shellcheck source=remote-maintenance.sh
. "$SCRIPT_DIR/remote-maintenance.sh"

usage() {
  cat <<'EOF'
usage:
  remote-opencode-exec.sh health
  remote-opencode-exec.sh fetch <owner/repo> [ref] --model provider/id [--variant name] [--owner-confirmation <reference>]
  remote-opencode-exec.sh run <owner/repo> [ref] --ticket <short> --model provider/id [--variant name] [--no-push] [--owner-confirmation <reference>] (--prompt <text> | -- <text>)
  remote-opencode-exec.sh review-handoff <session-id> <directory>

examples:
  remote-opencode-exec.sh fetch acme/app --model provider/id
  remote-opencode-exec.sh run acme/app --ticket abc123 --model provider/id -- "do the thing"
  (review/planning/decisions stay local) opencode-exec.sh --lane review --ticket abc123 --dir <main-dir> --task-class review -- "review the change"

env:
  OPENCODE_RUNNER_PASSWORD  runner basic-auth password (preferred)
  OPENCODE_RUNNER_URL       override base URL (default http://127.0.0.1:4096); non-loopback must be https
  OPENCODE_RUNNER_ALLOW_INSECURE_HTTP  exact 1 permits http to a non-loopback host (WARN; credentials in cleartext)
  OPENCODE_RUNNER_ENV       env file path (default ~/.config/<workspace-slug>/opencode-runner.env)
  OPENCODE_RUNNER_WAIT_TIMEOUT  single deadline secs for wait+poll (default 600)
  OPENCODE_RUNNER_MAX_SESSION_SEC  hard max session age secs (default 3600);
                            effective deadline is min(wait timeout, this cap)
  OPENCODE_RUNNER_MODEL     required model providerID/id (flag --model wins)
  OPENCODE_RUNNER_VARIANT   default variant (flag --variant wins; run falls back
                            to the lane file .variant; empty/missing omitted)
  OPENCODE_RUNNER_POLL_INTERVAL  wait-fallback poll seconds (default 3)
  OPENCODE_RUNNER_LOCK_DIR  per-repo lock dir (default $TMPDIR or /tmp)
  OPENCODE_RUNNER_MAX_CONCURRENT  remote concurrency cap: unset = uncapped;
                            integer >=1 caps concurrent fetch/run wrappers
                            (slot lockfiles in OPENCODE_RUNNER_LOCK_DIR;
                            over-cap refuses exit 1, never queues);
                            0/negative/non-integer exits 64 fail-closed
  OPENCODE_EXEC_STATE       dispatch log + last-run state dir
                            (default <platform-root>/.opencode-exec)

notes:
  - Every prompt (user and fixed internal) is risk-scanned beside the
    secret scan (check-brief-risk.sh): missing/error scanner aborts 64
    fail-closed; HIGH needs a verified --owner-confirmation GitHub
    reference for --repo (https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>,
    .../pull/<n>#..., or <owner>/<repo>#<n>; scripts/owner-confirm.sh),
    free text refused, verified before any session create; MED proceeds
    with a WARN note; LOW proceeds.
  - Never prints the password. Never sends GITHUB_TOKEN/GH_TOKEN.
    Password travels only in curl config on stdin (-K -), never in argv.
  - Session create sends only {location:{directory}}; no title, no model.
    --title is accepted for backward compat but ignored (never sent).
    Model is required for both fetch and run: --model providerID/id (or
    OPENCODE_RUNNER_MODEL; flag wins). Missing model exits 64. After each
    session create (fetch session and run session), POST
    /api/session/{id}/model
    {model:{providerID:"<before first />",id:"<after first />",variant?:"<v>"}}.
    Variant precedence: --variant flag, then OPENCODE_RUNNER_VARIANT, then
    the lane file .variant (run only). Empty variant is omitted from the
    body (key ABSENT, not null/empty). Value without a slash is
    rejected (exit 64). Allowlist mirrors opencode-exec.sh via
    routing.json (allowed_providers plus the free smoke exception only;
    other smoke-provider models rejected. Models from allowed providers
    pass this allowlist; designer/tester lanes still stay local by lane
    allowlist below). No runner default: every
    session gets an explicit model. GET /api/model lists
    available models for manual lookup.
  - Agent is derived from the lane file (run) or build (fetch). After the
    model POST and before the prompt, POST /api/session/{id}/agent
    {agent:"build"|"plan"} (prep sessions use build).
  - Prompt body is {text} (flat, no wrapper) where text is the lane header
    plus the task. Build task header: may edit files and run shell commands
    on the branch; leave changes uncommitted (the wrapper stages,
    credential-scans, commits, and pushes post-session via
    scripts/scripted-commit.sh; the model never stages/commits/pushes);
    never merge/tag. Finish session header (build lanes only): leave
    changes uncommitted, do not stage/commit/push, end with the done
    marker; refuses wrong branch and empty changes. Plan header:
    read-only, no shell, no edits, no commit. Header carries lane,
    agent, model, variant, ticket (repo), task-class. No extra flags.
  - Wait is POST /api/experimental/session/{id}/wait body {} (fast-path hint only).
    After the wait POST (success or failure), always poll
    GET /api/session/{id}/message?order=desc&limit=10 every
    OPENCODE_RUNNER_POLL_INTERVAL secs until a COMPLETE assistant reply
    (finish stop/completed or status completed with non-empty text;
    finish tool-calls and streaming partials ignored), or the single
    deadline for wait+poll elapses. The effective deadline is
    min(OPENCODE_RUNNER_WAIT_TIMEOUT, OPENCODE_RUNNER_MAX_SESSION_SEC
    default 3600): a hard max session age caps even a larger caller
    timeout. On timeout or pending-permission abort the wrapper calls
    POST /api/session/{id}/interrupt, then GETs the session to verify
    state (loud stderr if the interrupt fails or the session is still
    running); the return code stays the original nonzero timeout/abort.
    Never loops forever.
    Each poll also checks GET /api/session/{id}/permission and
    /api/session/{id}/form: any pending data id aborts nonzero and
    prints the session id plus request ids (reply manually via direct
    API calls to the reply endpoints, e.g. curl; the wrapper offers no
    reply subcommand and remote never auto-approves).
  - Machine final line (gated sessions only: fetch, main-dir prep,
    finish): the last non-empty line of the reply (trailing blank/CR-only
    lines ignored) must be exactly
    SABO_RESULT status=done branch=<branch> [sha=<40hex>] or
    SABO_RESULT status=blocked reason=<single-token-no-spaces>
    (wrapper-appended in those prompts; key order exact). The sha field
    is OPTIONAL (audit-p0 G7): when present it must be 40hex shape, but
    the finish/push site ignores it entirely (stale model-claimed shas
    never trusted; the wrapper verifies the scripted pushed sha against
    the remote ref itself). Status and branch come only from that line;
    prose mentioning blocked elsewhere is ignored. No strict marker is
    a hard error: the full reply is saved to
    <state>/<ticket-or-session>-transcript.txt (stderr names the path,
    message 'no machine final line') and the exit stays nonzero.
    Post-hoc checks: prep path+branch verification, finish marker
    branch equality, then scripted-push sha == remote ref. No-changes
    is encoded status=blocked reason=no-changes (finish marker) or
    helper exit 10 (scripted push). The main build task session and
    review-handoff are NOT marker-gated (handoff text only; plan lanes
    cannot produce a git sha; the finish session is the gate).
  - Diff is GET /api/vcs/diff?location[directory]=<dir>&mode=working
    (directory URL-encoded); the printed diff is the concatenated
    data[].patch unified diffs for local git apply. V1 shapes (old diff
    endpoints, git mode, session diff) are gone.
  - fetch: needs --model (or OPENCODE_RUNNER_MODEL). Creates a session
    at /workspace, sets the model+variant, sets agent build, prompts
    fetch-repo, waits, returns the /workspace/... directory path on stdout.
    Logs one TSV line to dispatch-log.tsv plus a per-ticket last-run file.
    Prep for every run is mandatory (see run): fetch, clean check, safe-attach.
  - run: build/build-fallback plus the read-only audits/architect lanes
    (audits/audits-fallback, architect/architect-fallback; default build).
    --task-class <class> threads into the prompt header + dispatch log
    (default build, architecture for architect lanes; flagship/architect
    runs require architecture|planning|unknown and log their reason).
    Review, planning, decisions lanes (and fallbacks) are rejected
    (exit 64); review/planning/decisions stay local. --ticket is required: every run first
    fetches the repo, then runs a mandatory main-dir prep session at the
    clone dir (fetch origin, derive BASE on the runner, recorded-base
    refusal, clean check, re-run-aware branch check, return to BASE when clean,
    safe-attach to opencode/<ticket> from <ref or derived base>; blocked marker
    on dirty | wrong-base | unpushed-commits | wrong-branch (BASE checkout fails)),
    then creates a session in the main checkout, sets model+variant, sets
    the lane agent, prompts the lane-header task, waits, prints the final
    assistant message plus the working diff. Holds the per-repo flock -n
    lock (fails fast when busy). Logs one TSV line plus last-run.
    Build lanes (build/build-fallback) then run a second finish session
    in the same clone (agent build) whose prompt never asks the model
    to stage/commit/push: leave changes uncommitted, end with
    SABO_RESULT status=done branch=<branch> (sha optional, ignored).
    The finish prompt refuses a wrong branch (not opencode/<ticket>, or
    dev/main/production) and empty changes (marker
    status=blocked reason=no-changes, skipped cleanly). On a done
    marker the wrapper enforces the marker branch name, then calls the
    scripted-commit helper in the local clone
    (OPENCODE_REMOTE_LOCAL_CLONE_DIR, default the clone dir path) with
    message "<lane>(<ticket>): sabo dispatch": stage, credential-scan
    (check-brief-secrets.sh, then gitleaks if on PATH), commit, push
    (never force). Helper outcomes map: 0 verified vs remote ref;
    10 no-changes; 21 credential-blocked (nonzero, loud, reply
    preserved); 22 wrong-branch blocked; 23 push-failed error naming
    the local sha. Any model-claimed sha in the marker is IGNORED.
    After a verified push the local wrapper calls
    scripts/pr-create.sh --repo <repo> --base dev --head
    opencode/<ticket> (never production; never merge; never tag) with
    the ## Agents & models footer; an existing dev-base PR for the head
    is reused (--base dev lookup, never a production-base PR) and its
    URL reported. Stdout and the dispatch log carry the branch SHA +
    PR URL. Audits/architect never push (read-only plan agent).
    --no-push suppresses finish+push+PR for any lane (diagnostic runs).
  - review-handoff: prints the final assistant text plus the working diff
    for a session id (a /workspace/... main checkout dir), then the
    local git apply + local review commands. Never applies or merges itself.
  - Locks: one flock -n lock per repo (sanitized owner_repo) in
    OPENCODE_RUNNER_LOCK_DIR; second holder fails fast (exit 1).
    Optional global cap OPENCODE_RUNNER_MAX_CONCURRENT=N (>=1;
    unset = uncapped): after the per-repo lock succeeds, numbered
    remote-slot-<i>.lock files (same lock dir) are tried in order;
    over-cap refuses exit 1 'remote concurrency cap reached (N
    active); retry'. No waiting/queueing in this runner. Invalid
    cap values exit 64 before any session.
  - Logging: one TSV line per fetch/run in
    <state>/dispatch-log.tsv (columns ts_epoch ts_iso lane agent model
    variant ticket task_class reason) plus per-ticket last-run.txt.
  - Do not clone locally. Runner clones/fetches with its own GITHUB_TOKEN.
EOF
}

main() {
  [ "$#" -ge 1 ] || { usage >&2; exit 64; }
  local cmd="$1"; shift
  case "$cmd" in
    health) cmd_health "$@" ;;
    fetch) cmd_fetch "$@" ;;
    run) cmd_run "$@" ;;
    review-handoff) cmd_review_handoff "$@" ;;
    worktree) echo "remote-opencode-exec: worktree command removed by ADR-009 (main-dir prep is mandatory for every run)" >&2; exit 64 ;;
    -h|--help|help) usage ;;
    *) usage >&2; exit 64 ;;
  esac
}

# Skip main when sourced (fixture tests source this file for its functions).
if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
  main "$@"
fi
