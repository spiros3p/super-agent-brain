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
ROOT="${OPENCODE_EXEC_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"
BASE="${OPENCODE_RUNNER_URL:-http://127.0.0.1:4096}"

# Runner URL gate (audit-p0 G3 / P0-8, S7): Basic-auth credentials must not
# travel in cleartext to a non-loopback host. Parse scheme://[user[:pass]@]
# host[:port][/path] (IPv6 hosts bracketed). Malformed (no scheme/host, bad
# port) refused; non-http(s) schemes refused always; loopback hosts
# (127.0.0.1, localhost, ::1; NOT 0.0.0.0) allow any http(s) scheme;
# non-loopback requires https unless OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1
# (exact), which warns loudly on stderr. Returns 64 on refusal.
validate_runner_url() {
  local url="${1:-$BASE}" scheme="" rest="" authority="" hostport="" host="" port="" after=""
  local scheme_lc="" host_lc="" malformed=1
  case "$url" in
    ''|*' '*|*$'\t'*|*$'\n'*|*://) malformed=1 ;;
    *) malformed=0 ;;
  esac
  if [ "${malformed:-0}" = "0" ]; then
    case "$url" in
      *://*) ;;
      *) malformed=1 ;;
    esac
  fi
  if [ "${malformed:-0}" = "0" ]; then
    scheme="${url%%://*}"
    rest="${url#*://}"
    case "$scheme" in
      [A-Za-z]*[!A-Za-z0-9+.-]*|[!A-Za-z]*) malformed=1 ;;
    esac
    [ -n "$rest" ] || malformed=1
  fi
  if [ "${malformed:-0}" = "0" ]; then
    authority="${rest%%/*}"
    authority="${authority%%\?*}"
    authority="${authority%%#*}"
    [ -n "$authority" ] || malformed=1
  fi
  if [ "${malformed:-0}" = "0" ]; then
    case "$authority" in
      *@*) hostport="${authority##*@}" ;;
      *) hostport="$authority" ;;
    esac
    [ -n "$hostport" ] || malformed=1
  fi
  if [ "${malformed:-0}" = "0" ]; then
    case "$hostport" in
      \[*\]*)
        host="${hostport#\[}"
        host="${host%%\]*}"
        after="${hostport#*\]}"
        case "$after" in
          "") ;;
          :*)
            port="${after#:}"
            [ -n "$port" ] || malformed=1
            ;;
          *) malformed=1 ;;
        esac
        ;;
      \[*) malformed=1 ;;
      *:*)
        host="${hostport%%:*}"
        port="${hostport#*:}"
        [ -n "$port" ] || malformed=1
        ;;
      *) host="$hostport" ;;
    esac
  fi
  if [ "${malformed:-0}" = "0" ]; then
    [ -n "$host" ] || malformed=1
    case "$host" in
      *[!A-Za-z0-9.:_-]*) malformed=1 ;;
    esac
    case "$port" in
      *[!0-9]*) malformed=1 ;;
    esac
  fi
  if [ "${malformed:-0}" = "1" ]; then
    echo "remote-opencode-exec: refusing malformed runner URL '$url' (need scheme://host[:port], e.g. https://runner.example:4096 or http://127.0.0.1:4096)" >&2
    return 64
  fi
  scheme_lc="$(printf '%s' "$scheme" | tr '[:upper:]' '[:lower:]')"
  host_lc="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
  case "$scheme_lc" in
    http|https) ;;
    *)
      echo "remote-opencode-exec: refusing runner URL '$url': scheme '$scheme_lc' not allowed (only http/https runner URLs are allowed)" >&2
      return 64
      ;;
  esac
  case "$host_lc" in
    127.0.0.1|localhost|::1) return 0 ;;
  esac
  case "$scheme_lc" in
    https) return 0 ;;
  esac
  if [ "${OPENCODE_RUNNER_ALLOW_INSECURE_HTTP:-}" = "1" ]; then
    echo "remote-opencode-exec: WARN: allowing insecure http runner URL '$url' because OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1; credentials may be exposed in cleartext" >&2
    return 0
  fi
  echo "remote-opencode-exec: refusing non-loopback http runner URL '$url': https required for non-loopback runner URLs (use https:// or set OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1 to opt in; credentials may be exposed over http)" >&2
  return 64
}
validate_runner_url "$BASE"
RUNNER_USER="opencode"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
ENV_FILE="${OPENCODE_RUNNER_ENV:-$HOME/.config/$WORKSPACE_SLUG/opencode-runner.env}"
RUNNER_PASS=""
# Canonical decimal for a digits-only string: strip leading zeros
# ("08" -> "8", "010" -> "10", "000" -> "0") so values are safe in
# $(( )) arithmetic (leading-zero octal trap: 08 errors, 010 becomes 8).
# Callers validate digits-only first.
normalize_decimal() {
  local v="${1:-}"
  while case "$v" in 0?*) true ;; *) false ;; esac; do
    v="${v#0}"
  done
  [ -n "$v" ] || v=0
  printf '%s' "$v"
}
WAIT_TIMEOUT="${OPENCODE_RUNNER_WAIT_TIMEOUT:-600}"
case "$WAIT_TIMEOUT" in
  ''|*[!0-9]*) ;;
  *) WAIT_TIMEOUT="$(normalize_decimal "$WAIT_TIMEOUT")" ;;
esac
POLL_INTERVAL="${OPENCODE_RUNNER_POLL_INTERVAL:-3}"
case "$POLL_INTERVAL" in
  ''|*[!0-9]*) ;;
  *) POLL_INTERVAL="$(normalize_decimal "$POLL_INTERVAL")" ;;
esac
LAST_PUSH_SID=""
REMOTE_LOCK_FD=""
REMOTE_SLOT_FD=""

die() { echo "remote-opencode-exec: $*" >&2; exit "${2:-1}"; }

CHECK_SECRETS="$SCRIPT_DIR/check-brief-secrets.sh"
# Scan prompt text before any session create. Fail closed 64. Never echoes text.
check_prompt_for_secrets() {
  local text="${1:-}"
  if [ ! -f "$CHECK_SECRETS" ]; then
    echo "remote-opencode-exec: missing secret checker: $CHECK_SECRETS" >&2
    return 64
  fi
  if ! printf '%s' "$text" | ( close_lock_fds_in_child; bash "$CHECK_SECRETS" ) >/dev/null 2>&1; then
    echo "remote-opencode-exec: prompt blocked by secret scan (strip secrets before dispatch)" >&2
    return 64
  fi
  return 0
}

CHECK_RISK="$SCRIPT_DIR/check-brief-risk.sh"
REMOTE_OWNER_CONFIRMATION=""
REMOTE_CONFIRM_REPO=""
# Risk scan beside the secret scan at every prompt site (audit-p0 G5):
# run check-brief-risk.sh on the same prompt text. Scanner missing or
# error -> abort 64 fail-closed. HIGH requires a verified
# --owner-confirmation GitHub reference for --repo (scripts/
# owner-confirm.sh); a supplied confirmation is verified at any level.
# MED proceeds with a WARN note; LOW proceeds.
check_prompt_risk() {
  local text="${1:-}"
  if [ ! -f "$CHECK_RISK" ]; then
    echo "remote-opencode-exec: missing risk checker: $CHECK_RISK" >&2
    return 64
  fi
  local out="" rc=0 level=""
  out="$(close_lock_fds_in_child; printf '%s' "$text" | bash "$CHECK_RISK" 2>/dev/null)" || rc=$?
  level="$(close_lock_fds_in_child; printf '%s\n' "$out" | sed -n 's/^risk:[[:space:]]*\([A-Z][A-Z]*\).*/\1/p' | head -n 1)"
  case "$rc:$level" in
    0:LOW|0:MED|3:HIGH) ;;
    *) echo "remote-opencode-exec: prompt risk scan failed (check-brief-risk.sh exit $rc, level '${level:-none}'); refusing fail-closed" >&2; return 64 ;;
  esac
  if [ -n "$REMOTE_OWNER_CONFIRMATION" ]; then
    if [ -z "$REMOTE_CONFIRM_REPO" ]; then
      echo "remote-opencode-exec: cannot determine repo for verification; refusing --owner-confirmation unverified" >&2
      return 64
    fi
    if ! ( close_lock_fds_in_child; owner_confirm_verified "$REMOTE_OWNER_CONFIRMATION" "$REMOTE_CONFIRM_REPO" ); then
      echo "remote-opencode-exec: refusing unverified --owner-confirmation: want a verified GitHub reference (https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>, .../pull/<n>#issuecomment-<id>, or <owner>/<repo>#<n> for $REMOTE_CONFIRM_REPO)" >&2
      return 64
    fi
  fi
  case "$level" in
    LOW) ;;
    MED) echo "remote-opencode-exec: WARN: prompt risk=MED ($out); proceeding" >&2 ;;
    HIGH)
      if [ -z "$REMOTE_OWNER_CONFIRMATION" ]; then
        echo "remote-opencode-exec: refusing HIGH-risk prompt ($out): pass --owner-confirmation '<owner/repo>#<issue>' or 'https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>' with a verified GitHub reference (free text refused)" >&2
        return 64
      fi
      echo "remote-opencode-exec: NOTE: prompt risk=HIGH proceeding with verified owner confirmation ($out)" >&2 ;;
  esac
  return 0
}

usage() {
  cat <<'EOF'
usage:
  remote-opencode-exec.sh health
  remote-opencode-exec.sh fetch <owner/repo> [ref] --model provider/id [--variant name] [--owner-confirmation <reference>]
  remote-opencode-exec.sh run <owner/repo> [ref] --ticket <short> --model provider/id [--variant name] [--no-push] [--owner-confirmation <reference>] (--prompt <text> | -- <text>)
  remote-opencode-exec.sh review-handoff <session-id> <directory>

examples:
  remote-opencode-exec.sh fetch acme/app --model opencode-go/minimax-m3.1-flash
  remote-opencode-exec.sh run acme/app --ticket abc123 --model opencode-go/minimax-m3.1-flash -- "do the thing"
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
    prints the session id plus request ids (reply manually via the reply
    endpoints; remote never auto-approves).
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

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"; }

# Fail closed: password must exist and be non-empty. Never print it.
load_password() {
  if [ -n "${OPENCODE_RUNNER_PASSWORD:-}" ]; then
    RUNNER_PASS="$OPENCODE_RUNNER_PASSWORD"
  elif [ -f "$ENV_FILE" ]; then
    load_env_file "$ENV_FILE" || { echo "remote-opencode-exec: cannot parse $ENV_FILE as data" >&2; exit 2; }
    RUNNER_PASS="${OPENCODE_RUNNER_PASSWORD:-}"
  fi
  [ -n "$RUNNER_PASS" ] || {
    echo "remote-opencode-exec: runner password missing (set OPENCODE_RUNNER_PASSWORD or $ENV_FILE)" >&2
    exit 2
  }
}

# Auth config on stdout, consumed via curl -K - (stdin). Password never in
# argv, so it never shows in ps. Escape \ and " for the quoted value.
auth_config() {
  local esc="${RUNNER_PASS//\\/\\\\}"
  esc="${esc//\"/\\\"}"
  printf 'user = "%s:%s"\n' "$RUNNER_USER" "$esc"
}

# FD discipline (mirror queue-pump.sh ~286: its supervisor spawn closes
# PUMP_LOCK_FD in the child): close the repo/slot lock fds inside the
# curl subshell before spawn, so a long-lived curl (wait POST bounded by
# the remaining deadline) never inherits them and can never extend a
# lock beyond this wrapper's life if the wrapper is killed. The closing
# affects only that subshell; the parent keeps both fds for its lifetime.
close_lock_fds_in_child() {
  [ -n "${REMOTE_LOCK_FD:-}" ] && exec {REMOTE_LOCK_FD}>&-
  [ -n "${REMOTE_SLOT_FD:-}" ] && exec {REMOTE_SLOT_FD}>&-
  return 0
}

# Run one external command in a subshell with the lock fds closed, so the
# child (and any orphaned descendant) can never keep a lock alive past
# this wrapper. Parent-held fds stay open in the wrapper itself.
without_lock_fds() { ( close_lock_fds_in_child; "$@" ); }

api_get() {
  local path="$1"
  auth_config | ( close_lock_fds_in_child; curl -sS --fail --max-time 30 -K - "$BASE$path" )
}

api_post() {
  local path="$1" body="$2" timeout="${3:-60}"
  { auth_config; printf 'header = "Content-Type: application/json"\n'; } | \
    ( close_lock_fds_in_child; curl -sS --fail --max-time "$timeout" -K - -d "$body" "$BASE$path" )
}

# Hard max session age (audit-p0 G6 / P0-4, E2): effective wait deadline is
# min(caller timeout, OPENCODE_RUNNER_MAX_SESSION_SEC, default 3600), even
# when the caller timeout is larger. Invalid/non-positive cap falls back
# to 3600 loudly; invalid timeout falls back to 600 loudly. Leading-zero
# values are canonicalized to decimal ("08" -> 8, "010" -> 10) before any
# comparison/output, so downstream $(( )) arithmetic never hits the octal
# trap; a zero cap ("0"/"000") still falls back to 3600 loudly.
effective_timeout_for() {
  local want="${1:-}" cap="${OPENCODE_RUNNER_MAX_SESSION_SEC:-3600}"
  case "$cap" in
    ''|*[!0-9]*)
      echo "remote-opencode-exec: WARN: invalid OPENCODE_RUNNER_MAX_SESSION_SEC '$cap'; using 3600" >&2
      cap=3600 ;;
    *)
      cap="$(normalize_decimal "$cap")" ;;
  esac
  if [ "$cap" -eq 0 ]; then
    echo "remote-opencode-exec: WARN: invalid OPENCODE_RUNNER_MAX_SESSION_SEC '0'; using 3600" >&2
    cap=3600
  fi
  case "$want" in
    ''|*[!0-9]*)
      echo "remote-opencode-exec: WARN: invalid wait timeout '${want:-}'; using 600" >&2
      want=600 ;;
    *)
      want="$(normalize_decimal "$want")" ;;
  esac
  if [ "$want" -gt "$cap" ]; then printf '%s' "$cap"; else printf '%s' "$want"; fi
}

# Interrupt a running remote session (audit-p0 G6 / P0-4, E2). Same curl
# auth conventions as every api_post call site; body {} per runner API.
api_interrupt_session() {
  local sid="${1:-}"
  [ -n "$sid" ] || return 1
  api_post "/api/session/$sid/interrupt" '{}' 30 >/dev/null
}

# True (return 0) when GET /api/session/{id} reports the session still
# running (status/state running-like, or a boolean running=true). Any
# unreadable/unparseable response is treated as not-proven-running.
session_is_running() {
  local sid="${1:-}" raw="" state=""
  [ -n "$sid" ] || return 1
  raw="$(close_lock_fds_in_child; api_get "/api/session/$sid" 2>/dev/null)" || return 1
  state="$(close_lock_fds_in_child; printf '%s' "$raw" | jq -r '((.data.status // .data.state // .status // .state // "") | tostring | ascii_downcase)' 2>/dev/null || true)"
  case "$state" in
    running|run|busy|active|working|in_progress|in-progress) return 0 ;;
    *running*|*busy*)
      case "$state" in
        *not*|*idle*|*complete*|*done*|*finished*) ;;
        *) return 0 ;;
      esac ;;
  esac
  if [ "$(close_lock_fds_in_child; printf '%s' "$raw" | jq -r '(.data.running // .running // false) | tostring' 2>/dev/null || true)" = "true" ]; then
    return 0
  fi
  return 1
}

# Interrupt-then-verify discipline for timeout/abort exits (G6): call the
# interrupt endpoint, then GET the session. Failures are loud on stderr
# but this helper NEVER converts the caller's failure into a success:
# callers keep their original nonzero return code regardless.
interrupt_session_and_verify() {
  local sid="${1:-}" rc=0
  [ -n "$sid" ] || return 0
  api_interrupt_session "$sid" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "remote-opencode-exec: interrupt call failed for session $sid (exit $rc); session may still be running" >&2
  fi
  if session_is_running "$sid"; then
    if [ "$rc" -ne 0 ]; then
      echo "remote-opencode-exec: interrupt failed and session still running (session $sid)" >&2
    else
      echo "remote-opencode-exec: interrupt sent but session still running (session $sid)" >&2
    fi
  fi
  return 0
}

# Extract session id from create-session response (data.id first, then .id).
session_id_of() {
  ( close_lock_fds_in_child; jq -r '.data.id // .id // empty' ) 2>/dev/null || true
}

# Newest COMPLETE assistant message text. API returns order=desc, newest first,
# so the FIRST complete assistant with non-empty text wins. Complete requires
# finish/stop: finish/finishReason/finish_reason must be stop/completed/complete/
# done/success/finished, or status/state must be completed/complete/done/success/
# finished/stop. finish tool-calls is intermediate (never complete), even with
# time.completed set. time.completed alone never counts. Messages with no
# completion markers are accepted (backward compat). Tool-only messages (no
# text) are skipped via the non-empty text filter. Handles content-string,
# content-array, parts-array, info/parts, text/body shapes, and
# array/messages/data envelopes.
last_assistant_text() {
  ( close_lock_fds_in_child; jq -r '
    def part_text:
      if type == "string" then .
      elif type == "object" then ((.text // .content // .body // empty) | if type == "string" then . else empty end)
      else empty end;
    def msg_text:
      if (.content? | type) == "string" then .content
      elif (.content? | type) == "array" then ([.content[] | part_text] | join("\n"))
      elif (.parts? | type) == "array" then ([.parts[] | part_text] | join("\n"))
      elif (.text? | type) == "string" then .text
      elif (.body? | type) == "string" then .body
      else empty end;
    def msgs:
      if type == "array" then .
      elif type == "object" and (.messages? | type) == "array" then .messages
      elif type == "object" and (.data? | type) == "array" then .data
      else [] end;
    def role_of:
      if type == "object"
      then ((.role // .type // .info.role? // .sender // .author // "") | tostring)
      else "" end;
    def is_assistant: (role_of | ascii_downcase | contains("assist"));
    def is_complete:
      if (has("finish") or has("finishReason") or has("finish_reason")) then
        (((.finish // .finishReason // .finish_reason // "") | tostring) | ascii_downcase)
        | (. == "stop" or . == "completed" or . == "complete" or . == "done" or . == "success" or . == "finished")
      elif (has("status") or has("state")) then
        (((.status // .state // "") | tostring) | ascii_downcase)
        | (. == "completed" or . == "complete" or . == "done" or . == "success" or . == "finished" or . == "stop")
      elif ((.time? | type) == "object") and (.time | has("completed")) then
        false
      else true end;
    (msgs | map(select(is_assistant and is_complete) | msg_text | select(. != "" and . != null)))
    | first // empty
  ' ) 2>/dev/null || true
}

workspace_path_of_text() {
  ( close_lock_fds_in_child; grep -oE '/workspace/[^[:space:]`"'"'"'()]+' | tail -n 1 | sed 's/[.,;:]*$//' ) || true
}

# Branch naming for the main-dir flow: the remote build runs on branch
# opencode/<ticket> in the repo main checkout, then build inside it.
maindir_branch_of() {
  local t="${1:-}"
  [ -n "$t" ] || { echo "remote-opencode-exec: run needs --ticket <short>" >&2; return 64; }
  case "$t" in
    *';'*|*'&'*|*'`'*|*'$'*|*' '*|*$'\t'*|*$'\n'*)
      echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
  esac
  case "$t" in
    [A-Za-z0-9]*)
      case "$t" in
        *[!A-Za-z0-9._-]*|*..*|*//*) echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
      esac
      ;;
    *) echo "remote-opencode-exec: bad ticket '$t'" >&2; return 64 ;;
  esac
  printf 'opencode/%s' "$t"
}

# Validate a ref against the allowlist ([A-Za-z0-9._/-], start
# alphanumeric). Empty is OK (auto-derive: never silently assume dev).
# Rejects ; & whitespace / newline plus .. and // explicitly.
maindir_ref_check() {
  local r="${1:-}"
  [ -z "$r" ] && return 0
  case "$r" in
    *';'*|*'&'*|*'`'*|*'$'*|*' '*|*$'\t'*|*$'\n'*|*'"'*|*"'"*|*'\\'*)
      echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
  esac
  case "$r" in
    [A-Za-z0-9]*)
      case "$r" in
        *[!A-Za-z0-9._/-]*|*..*|*//*) echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
      esac
      ;;
    *) echo "remote-opencode-exec: bad ref '$r'" >&2; return 64 ;;
  esac
  return 0
}

maindir_ref_of() {
  local r="${1:-}"
  if [ -z "$r" ]; then return 0; fi
  maindir_ref_check "$r" || return 64
  printf '%s' "$r"
}

# Fixed prep prompt: fetch, clean check, re-run-aware branch check, return
# to BASE, safe-attach the main checkout to branch opencode/<ticket> from
# <explicit ref or auto-derived base> without moving any branch (never -B).
# Empty ref auto-derives BASE on the runner: refresh origin/HEAD
# (git remote set-head origin --auto), BASE is the origin/HEAD target with
# the refs/remotes/origin/ prefix stripped (short branch name, so
# git checkout BASE never detaches HEAD); fall back to the ticket branch's
# recorded base (git config branch.<branch>.opencodeBase); then dev if
# refs/remotes/origin/dev exists else main; verify refs/remotes/origin/BASE
# exists. Refuse a recorded-base mismatch like the local wrapper. Require a
# clean tree, then allow a re-run: a CLEAN branch that already exists on
# origin (refs/remotes/origin/<branch>) with the recorded base equal to BASE
# may proceed even with commits beyond BASE (fix-up build on the pushed
# branch); otherwise a branch with commits beyond BASE finishes blocked
# (reason=branch-has-commits). Then return to BASE before attaching (so a
# stale ticket branch cannot wedge the next run, and a blocked reply never
# leaves the checkout switched). Blocked when dirty, on a recorded-base
# mismatch, when the branch has unpushed commits beyond base, or when the
# BASE checkout fails (reason=wrong-branch). The reply carries the path on
# one line and the strict SABO_RESULT marker (branch=...) as its final
# line, so the local side can verify both. Never commit, never push.
maindir_prompt_of() {
  local ticket="${1:-}" ref="${2:-}"
  local branch base
  branch="$(maindir_branch_of "$ticket")" || return 64
  base="$(maindir_ref_of "$ref")" || return 64
  if [ -z "$base" ]; then
    printf '%s' "In the main checkout: fetch origin (git fetch --prune). Derive BASE: refresh origin/HEAD (git remote set-head origin --auto); BASE is the origin/HEAD target (refs/remotes/origin/HEAD) with the refs/remotes/origin/ prefix stripped (short branch name, so git checkout BASE never detaches HEAD); if missing, use the ticket branch recorded base (git config branch.$branch.opencodeBase); if still missing, use dev if refs/remotes/origin/dev exists else main; verify refs/remotes/origin/BASE exists, else finish with final line SABO_RESULT status=blocked reason=no-base (nothing after the final line). If branch $branch has a recorded base (git config branch.$branch.opencodeBase) that differs from BASE, do not edit anything and finish with final line SABO_RESULT status=blocked reason=wrong-base (nothing after the final line). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch $branch has commits not on BASE (git log BASE..$branch shows output), allow it only when refs/remotes/origin/$branch exists, any recorded base (git config branch.$branch.opencodeBase) equals BASE, and all branch commits are already on origin (git rev-list --count origin/$branch..$branch outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not $branch, switch to BASE (git checkout BASE) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on $branch proceed; else if $branch exists, check it out (git checkout $branch); else create it from BASE (git checkout -b $branch BASE) and record BASE (git config branch.$branch.opencodeBase BASE). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=$branch sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
    return 0
  fi
  printf '%s' "In the main checkout: fetch origin (git fetch --prune). Require a clean tree (git status --porcelain must be empty); if dirty, do not edit anything and finish with final line SABO_RESULT status=blocked reason=dirty (nothing after the final line). If branch $branch has commits not on $base (git log $base..$branch shows output), allow it only when refs/remotes/origin/$branch exists, any recorded base (git config branch.$branch.opencodeBase) equals $base, and all branch commits are already on origin (git rev-list --count origin/$branch..$branch outputs 0) (clean re-run on the pushed branch: proceed to safe-attach below); otherwise do not edit anything and finish with final line SABO_RESULT status=blocked reason=branch-has-commits (nothing after the final line). If the current branch is not $branch, switch to $base (git checkout $base) since the tree is already verified clean and the branch is already verified free of unpushed commits; only finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line) if that checkout fails. Otherwise safe-attach without moving any branch (never -B): if on $branch proceed; else if $branch exists, check it out (git checkout $branch); else create it from $base (git checkout -b $branch $base) and record it (git config branch.$branch.opencodeBase $base). Do not edit other files. Do not commit, push, merge, or tag; leave changes uncommitted. Reply with the absolute main checkout path on one line, then a final line exactly SABO_RESULT status=done branch=$branch sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. On any refusal above, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
}

# Newest /workspace/... path in the reply text, trailing punctuation and
# exactly one trailing slash stripped. The reply must carry the absolute
# main checkout path; takes the LAST match.
maindir_path_of_text() {
  local cand
  cand="$(close_lock_fds_in_child; workspace_path_of_text | tail -n 1 || true)"
  while true; do
    case "$cand" in
      */) cand="${cand%/}" ;;
      *) break ;;
    esac
  done
  printf '%s' "$cand"
}

# Newest opencode/<ticket> branch token in the reply text.
maindir_branch_of_text() {
  ( close_lock_fds_in_child; grep -oE 'opencode/[A-Za-z0-9._-]+' 2>/dev/null | tail -n 1 | sed -e 's/[.,;:]*$//' ) || true
}

# Verify the reported branch equals opencode/<ticket>.
maindir_verify_branch() {
  local ticket="${1:-}" reported="${2:-}"
  [ -n "$ticket" ] && [ -n "$reported" ] || { echo "remote-opencode-exec: maindir verify needs ticket and branch" >&2; return 64; }
  local want
  want="$(maindir_branch_of "$ticket")" || return 64
  if [ "$reported" = "$want" ]; then return 0; fi
  echo "remote-opencode-exec: maindir branch $reported != $want" >&2
  return 1
}

# Verify the reported main checkout path equals the clone dir exactly.
maindir_verify_path() {
  local clone="${1:-}" reported="${2:-}"
  [ -n "$clone" ] && [ -n "$reported" ] || { echo "remote-opencode-exec: maindir verify needs clone dir and main checkout path" >&2; return 64; }
  local want="$clone"
  while true; do
    case "$want" in
      */) want="${want%/}" ;;
      *) break ;;
    esac
  done
  if [ "$reported" = "$want" ]; then return 0; fi
  echo "remote-opencode-exec: maindir path $reported != $want" >&2
  return 1
}

create_session() {
  local dir="$1"
  local body sid
  body="$(close_lock_fds_in_child; session_body_of "$dir")"
  sid="$(close_lock_fds_in_child; api_post "/api/session" "$body" 60 | session_id_of)"
  [ -n "$sid" ] || { echo "remote-opencode-exec: session create returned no id" >&2; exit 1; }
  printf '%s' "$sid"
}

# Pure body builders (tested offline; keep exact contract shapes here).
session_body_of() {
  local dir="$1"
  ( close_lock_fds_in_child; jq -n --arg d "$dir" '{location: {directory: $d}}' )
}

prompt_body_of() {
  local text="$1"
  ( close_lock_fds_in_child; jq -n --arg p "$text" '{text: $p}' )
}

# Pure model body builder. Splits on the FIRST slash: providerID is before,
# id is after (id may itself contain slashes). Rejects values without a slash.
# Optional second arg is the variant: included only when non-empty and not "-".
# Empty variant leaves the key ABSENT (never null/empty string).
model_body_of() {
  local m="$1" v="${2:-}"
  case "$m" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$m')" >&2; return 64 ;;
  esac
  local prov="${m%%/*}" mid="${m#*/}"
  if [ -n "$v" ] && [ "$v" != "-" ]; then
    ( close_lock_fds_in_child; jq -n --arg p "$prov" --arg i "$mid" --arg v "$v" '{model: {providerID: $p, id: $i, variant: $v}}' )
  else
    ( close_lock_fds_in_child; jq -n --arg p "$prov" --arg i "$mid" '{model: {providerID: $p, id: $i}}' )
  fi
}

# Variant precedence: explicit flag > OPENCODE_RUNNER_VARIANT > lane default.
# Empty result means omit. Normalizes "-" to empty.
resolve_variant() {
  local flag_v="${1:-}" lane_v="${2:-}"
  local v=""
  if [ -n "$flag_v" ]; then v="$flag_v";
  elif [ -n "${OPENCODE_RUNNER_VARIANT:-}" ]; then v="$OPENCODE_RUNNER_VARIANT";
  else v="$lane_v"; fi
  [ "$v" = "-" ] && v=""
  printf '%s' "$v"
}

# Model allowlist mirrors opencode-exec.sh via dispatch-rules.sh (remote
# message style). Returns 64 on violation.
check_model_allowed() {
  local m="$1"
  local custom_providers
  custom_providers="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
  dr_model_shape_ok "remote-opencode-exec:" remote "" "$m" || return 64
  dr_model_provider_ok "remote-opencode-exec:" remote "$m" "$custom_providers" || return 64
}

# Lane file helpers (run derives agent + default variant from the lane file).
lane_file_of() {
  printf '%s/opencode/models/%s.json' "$ROOT" "$1"
}

lane_agent_of() {
  ( close_lock_fds_in_child; jq -r '.agent // empty' "$(lane_file_of "$1")" ) 2>/dev/null || true
}

lane_variant_of() {
  ( close_lock_fds_in_child; jq -r '.variant // empty' "$(lane_file_of "$1")" ) 2>/dev/null || true
}

# Pure agent body builder. Only build|plan.
agent_body_of() {
  local a="$1"
  case "$a" in
    build|plan) ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$a')" >&2; return 64 ;;
  esac
  ( close_lock_fds_in_child; jq -n --arg a "$a" '{agent: $a}' )
}

# POST the agent after the model POST, before the prompt.
set_session_agent() {
  local sid="$1" a="$2"
  case "$a" in
    build|plan) ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$a')" >&2; exit 64 ;;
  esac
  local body
  body="$(close_lock_fds_in_child; agent_body_of "$a")" || exit 64
  api_post "/api/session/$sid/agent" "$body" 30 >/dev/null
}

# Lane context pack: fixed header prepended to every run task.
# build may edit/run (no commit: leave changes uncommitted for the review
# handoff; no push/merge/tag); plan is read-only, no shell.
remote_task_prompt_of() {
  local lane="$1" agent="$2" model="$3" variant="$4" ticket="$5" task_class="$6"
  shift 6
  local text="$*"
  local vdisplay="${variant:-}"
  [ -z "$vdisplay" ] && vdisplay="-"
  local rules=""
  case "$agent" in
    build) rules="You may edit files and run shell commands on the branch. Do not commit, push, merge, or tag; leave changes uncommitted for the review handoff (the wrapper stages, scans, commits, and pushes post-session; never stage, commit, or push yourself). Stop at reviewable result." ;;
    plan) rules="Read-only: do not edit files, do not run shell commands, do not commit. Answer only." ;;
    *) echo "remote-opencode-exec: agent must be build or plan (got '$agent')" >&2; return 64 ;;
  esac
  printf '[remote-runner lane=%s agent=%s model=%s variant=%s ticket=%s task-class=%s]\n%s\n\n%s\n' \
    "$lane" "$agent" "$model" "$vdisplay" "$ticket" "$task_class" "$rules" "$text"
}

# Commit+push helpers (owner decision 2026-11-30: remote build runs deliver a
# pushed branch + dev PR; audits/architect stay read-only and never push).
# Only build/build-fallback push; --no-push suppresses push+PR for any lane.
lane_allows_push() {
  case "${1:-}" in
    build|build-fallback) return 0 ;;
    *) return 1 ;;
  esac
}

# One-line commit summary: first non-empty line of the task reply (or the
# ticket when empty), single-spaced, capped at 72 chars.
push_summary_of() {
  local text="${1:-}" fallback="${2:-}"
  local line
  line="$(printf '%s' "$text" | sed -n '/[^[:space:]]/{s/^[[:space:]]*//;s/[[:space:]]*$//;p;q;}')"
  [ -n "$line" ] || line="$fallback"
  line="$(printf '%s' "$line" | LC_ALL=C tr -cd 'A-Za-z0-9 .,:/()#&_+-')"
  line="$(printf '%s' "$line" | tr '\t' ' ' | tr -s ' ' | sed 's/^ //;s/ $//')"
  printf '%.72s' "$line"
}

# Commit title: <lane>(<ticket>): <summary>.
push_title_of() {
  local lane="${1:-}" ticket="${2:-}" summary="${3:-}"
  printf '%s(%s): %s' "$lane" "$ticket" "$summary"
}

# Fixed finish-session prompt for the same clone (agent build, audit-p0
# G7): the model NEVER stages, commits, or pushes. It leaves changes
# uncommitted and ends with the done marker (sha optional, ignored if
# present); the wrapper runs the scripted-commit helper itself. Refuses
# a wrong branch (not opencode/<ticket>, or dev/main/production) and
# empty changes (marker blocked reason=no-changes, skipped cleanly).
# Never merge/tag/base=production.
finish_prompt_of() {
  local ticket="${1:-}" lane="${2:-}"
  local branch
  branch="$(maindir_branch_of "$ticket")" || return 64
  case "$lane" in
    build|build-fallback) ;;
    *) echo "remote-opencode-exec: finish lane must be build/build-fallback (got '$lane')" >&2; return 64 ;;
  esac
  printf 'On branch %s: leave all changes uncommitted. Do not stage, commit, or push anything; the wrapper stages, credential-scans, commits, and pushes itself after your reply, so never run any git staging, committing, or pushing commands. If git status --porcelain is empty, do nothing and finish with final line SABO_RESULT status=blocked reason=no-changes (nothing after the final line). Check the current branch (git branch --show-current): if it is not %s, or is dev, main, or production, finish with final line SABO_RESULT status=blocked reason=wrong-branch (nothing after the final line). Otherwise finish with final line exactly SABO_RESULT status=done branch=%s; nothing after the final line. The sha field is optional and ignored if present; do not create any commit to manufacture one. Do not merge, do not tag, never use base production. On refusal the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces> as specified above; nothing after it.' \
    "$branch" "$branch" "$branch"
}

# Local clone for the scripted push (audit-p0 G7): OPENCODE_REMOTE_
# LOCAL_CLONE_DIR wins; otherwise the clone dir path from the runner
# session (same path when the runner shares this filesystem).
remote_local_clone_dir_of() {
  if [ -n "${OPENCODE_REMOTE_LOCAL_CLONE_DIR:-}" ]; then
    printf '%s' "$OPENCODE_REMOTE_LOCAL_CLONE_DIR"
    return 0
  fi
  printf '%s' "${1:-}"
}

# Scripted stage/scan/commit/push in the local clone via the shared
# helper. Prints only the sha on stdout (0 and 23); returns the helper
# codes (0 pushed, 10 no-changes, 21 credential, 22 wrong-branch,
# 23 push-failed, 24 other). A 21 may be the helper's post-commit
# gitleaks range scan: the commit then stays local/unpushed in the
# clone and the wrapper maps it exactly like a staged-scan 21 below.
# Seam stubbed by fixture tests.
scripted_remote_push() {
  ( close_lock_fds_in_child; scripted_commit_push "${1:-}" "${2:-}" "${3:-}" "${4:-}" )
}

# PR base guard: never production.
pr_base_check() {
  case "${1:-}" in
    production) echo "remote-opencode-exec: PR base must never be production" >&2; return 64 ;;
    "") echo "remote-opencode-exec: PR base is required" >&2; return 64 ;;
    *) return 0 ;;
  esac
}

# Machine-readable final line (audit-p0 G6 / P0-4, E3/C3; sha optional
# since G7): the LAST NON-EMPTY line of a gated reply must be exactly
# one of
#   SABO_RESULT status=done branch=<branch> [sha=<40hex>]
#   SABO_RESULT status=blocked reason=<single-token-no-spaces>
# The sha field is OPTIONAL (present only in 40hex shape when given)
# and is IGNORED at the finish/push site. Exact key order, single
# spaces, nothing else on the line. Trailing blank/CR-only lines after
# the marker are ignored (trailing CRs are stripped from the candidate
# line itself, CRLF); a marker on any earlier line — prose after it, or
# inside a fenced block — is NOT a final line and does not match.
# Malformed markers (short sha, extra tokens, wrong order, bad branch)
# on the last non-empty line do not match either. Prose anywhere else
# in the reply (including any blocked-word mention) is ignored for
# status. Prints "status=... branch=... [sha=...]" or
# "status=blocked reason=..." and returns 0; last non-empty line is
# not a strict marker -> prints nothing, returns 1.
parse_final_result() {
  local msg="${1:-}" line="" branch="" sha="" reason=""
  local -a _lines=()
  while IFS= read -r line || [ -n "$line" ]; do
    _lines+=("$line")
  done <<<"$msg"
  local i="${#_lines[@]}"
  while [ "$i" -gt 0 ]; do
    i=$((i - 1))
    line="${_lines[$i]}"
    while case "$line" in *$'\r') true ;; *) false ;; esac; do
      line="${line%$'\r'}"
    done
    [ -z "$line" ] && continue
    if [[ "$line" =~ ^SABO_RESULT\ status=done\ branch=([A-Za-z0-9][A-Za-z0-9._/-]*)(\ sha=([0-9a-fA-F]{40}))?$ ]]; then
      branch="${BASH_REMATCH[1]}"
      sha="${BASH_REMATCH[3]:-}"
      case "$branch" in
        *..*|*//*|*/) return 1 ;;
      esac
      if [ -n "$sha" ]; then
        printf 'status=done branch=%s sha=%s' "$branch" "$sha"
      else
        printf 'status=done branch=%s' "$branch"
      fi
      return 0
    fi
    if [[ "$line" =~ ^SABO_RESULT\ status=blocked\ reason=([A-Za-z0-9][A-Za-z0-9._-]*)$ ]]; then
      reason="${BASH_REMATCH[1]}"
      printf 'status=blocked reason=%s' "$reason"
      return 0
    fi
    return 1
  done
  return 1
}

# Value of <key> in a parse_final_result line (status|branch|sha|reason).
result_value_of() {
  local parsed="${1:-}" key="${2:-}" tok=""
  for tok in $parsed; do
    case "$tok" in
      "$key="*) printf '%s' "${tok#"$key="}"; return 0 ;;
    esac
  done
  return 1
}

# State dir (existing OPENCODE_EXEC_STATE convention, same resolution as
# dispatch_log_file/write_last_run).
state_dir_of() {
  printf '%s' "${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
}

# Save the full reply text to <state>/<hint>-transcript.txt
# deterministically; prints the path. Hint is sanitized like repo slugs.
save_transcript() {
  local msg="${1:-}" hint="${2:-session}" safe="" st="" path=""
  safe="$(close_lock_fds_in_child; printf '%s' "$hint" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_')"
  [ -n "$safe" ] || safe="session"
  st="$(close_lock_fds_in_child; state_dir_of)"
  without_lock_fds mkdir -p "$st" || return 1
  path="$st/$safe-transcript.txt"
  printf '%s' "$msg" >"$path" || return 1
  printf '%s' "$path"
}

# Require a strict marker line: prints the parsed line on success. On
# failure saves the full transcript, names its path on stderr with the
# distinct 'no machine final line' message, and returns 1 (hard error).
require_final_result() {
  local msg="${1:-}" hint="${2:-session}" sid="${3:-}" parsed="" tpath=""
  if parsed="$(parse_final_result "$msg")"; then
    printf '%s' "$parsed"
    return 0
  fi
  tpath="$(close_lock_fds_in_child; save_transcript "$msg" "$hint" 2>/dev/null || true)"
  echo "remote-opencode-exec: no machine final line in reply (session ${sid:-$hint}); transcript saved to ${tpath:-<unsaved>}" >&2
  return 1
}

# Existing PR URL for a head on the dev base only (empty when none).
# --base dev is always passed so an open PR to another base (e.g.
# production) is never reused. Stubbed in offline tests.
pr_url_for_head() {
  local repo="$1" head="$2"
  ( close_lock_fds_in_child; "$SCRIPT_DIR/gh-agent.sh" pr list --repo "$repo" --head "$head" --base dev --json url \
    --jq '.[0].url // empty' ) 2>/dev/null || true
}

# Remote SHA of refs/heads/<branch> (opencode/<ticket> includes its slash).
# Verified after the scripted push: the pushed SHA (from the helper,
# never a model-claimed marker sha) must equal the remote ref,
# otherwise the push did not land (stale/old SHA rejected).
remote_sha_of() {
  local repo="$1" branch="$2"
  ( close_lock_fds_in_child; "$SCRIPT_DIR/gh-agent.sh" api "repos/$repo/git/ref/heads/$branch" \
    --jq '.object.sha // empty' ) 2>/dev/null || true
}

# True when the remote ref for <branch> equals <sha>.
verify_push_sha() {
  local repo="${1:-}" branch="${2:-}" sha="${3:-}"
  [ -n "$repo" ] && [ -n "$branch" ] && [ -n "$sha" ] || return 1
  case "$sha" in
    *[!0-9a-fA-F]*) return 1 ;;
  esac
  [ "${#sha}" -eq 40 ] || return 1
  local remote
  remote="$(close_lock_fds_in_child; remote_sha_of "$repo" "$branch")"
  [ -n "$remote" ] || return 1
  [ "$remote" = "$sha" ]
}

# Shared finish session in the same clone (agent build, audit-p0 G7):
# the model leaves changes uncommitted and ends with the done marker;
# the wrapper scripted-pushes itself afterwards (never prompted to
# commit/push). Prints the full finish reply on stdout; sid in
# LAST_PUSH_SID. Returns the wait code. Name kept for the fixture seam.
do_push_commit() {
  local dir="$1" ticket="${2:-}" lane="${3:-}" model="${4:-}" variant="${5:-}" summary="${6:-}"
  maindir_branch_of "$ticket" >/dev/null || return 64
  local prompt sid msg
  prompt="$(close_lock_fds_in_child; finish_prompt_of "$ticket" "$lane")" || return 64
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  sid="$(close_lock_fds_in_child; create_session "$dir")"
  LAST_PUSH_SID="$sid"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "build"
  send_prompt "$sid" "$prompt"
  wait_session "$sid" || return $?
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  [ -n "$msg" ] || die "push: empty assistant reply (session $sid)" 1
  printf '%s' "$msg"
}

# Pending permission/form request ids. Reads a GET
# /api/session/{id}/permission or /form body on stdin; prints one id per
# line from the .data array (form items may carry .id or .formID).
# Anything else yields empty.
request_ids_of() {
  ( close_lock_fds_in_child; jq -r '.data? // empty | if type == "array" then .[] | select(type == "object") | (.id // .formID // .requestID // empty) | select(. != "") else empty end' ) 2>/dev/null || true
}

# Abort helper: returns 1 and prints session + request ids when anything
# pends on the permission or form endpoints. Returns 0 when clear.
# Fail closed: if either endpoint errors, returns non-JSON, or returns JSON
# without a .data array, abort nonzero with the session id instead of
# treating empty as clear and waiting.
check_blocked_requests() {
  local sid="$1"
  local perm_raw form_raw perm form all ids
  if ! perm_raw="$(close_lock_fds_in_child; api_get "/api/session/$sid/permission" 2>/dev/null)"; then
    echo "remote-opencode-exec: session $sid permission check failed (endpoint error)" >&2
    return 1
  fi
  if ! form_raw="$(close_lock_fds_in_child; api_get "/api/session/$sid/form" 2>/dev/null)"; then
    echo "remote-opencode-exec: session $sid form check failed (endpoint error)" >&2
    return 1
  fi
  if [ -z "$(close_lock_fds_in_child; printf '%s' "$perm_raw" | tr -d '[:space:]')" ]; then
    echo "remote-opencode-exec: session $sid permission check failed (empty response)" >&2
    return 1
  fi
  if [ -z "$(close_lock_fds_in_child; printf '%s' "$form_raw" | tr -d '[:space:]')" ]; then
    echo "remote-opencode-exec: session $sid form check failed (empty response)" >&2
    return 1
  fi
  if ! printf '%s' "$perm_raw" | ( close_lock_fds_in_child; jq -e '.data | type == "array"' ) >/dev/null 2>&1; then
    echo "remote-opencode-exec: session $sid permission check failed (invalid response)" >&2
    return 1
  fi
  if ! printf '%s' "$form_raw" | ( close_lock_fds_in_child; jq -e '.data | type == "array"' ) >/dev/null 2>&1; then
    echo "remote-opencode-exec: session $sid form check failed (invalid response)" >&2
    return 1
  fi
  perm="$(close_lock_fds_in_child; printf '%s' "$perm_raw" | request_ids_of || true)"
  form="$(close_lock_fds_in_child; printf '%s' "$form_raw" | request_ids_of || true)"
  all="$(close_lock_fds_in_child; printf '%s\n%s\n' "$perm" "$form" | grep -v '^$' || true)"
  if [ -n "$all" ]; then
    ids="$(close_lock_fds_in_child; printf '%s\n' "$all" | paste -sd' ' -)"
    echo "remote-opencode-exec: session $sid blocked on permission/form: $ids" >&2
    return 1
  fi
  return 0
}

# Reply body builders (manual recovery; the poll loop never auto-approves).
permission_reply_body_of() {
  local r="$1"
  case "$r" in
    once|always|reject) ;;
    *) echo "remote-opencode-exec: reply must be once|always|reject (got '$r')" >&2; return 64 ;;
  esac
  ( close_lock_fds_in_child; jq -n --arg r "$r" '{decision: $r}' )
}

form_reply_body_of() {
  local v="$1"
  ( close_lock_fds_in_child; jq -n --argjson v "$v" '{answer: $v}' )
}

reply_permission() {
  local sid="$1" req="$2" decision="$3"
  local body
  body="$(close_lock_fds_in_child; permission_reply_body_of "$decision")" || exit 64
  api_post "/api/session/$sid/permission/$req/reply" "$body" 30 >/dev/null
}

reply_form() {
  local sid="$1" req="$2" value="$3"
  local body
  body="$(close_lock_fds_in_child; form_reply_body_of "$value")"
  api_post "/api/session/$sid/form/$req/reply" "$body" 30 >/dev/null
}

cancel_form() {
  local sid="$1" req="$2" message="${3:-}"
  local path="/api/session/$sid/form/$req"
  if [ -n "$message" ]; then
    message="$(close_lock_fds_in_child; printf '%s' "$message" | jq -sRr @uri)"
    path="$path?message=$message"
  fi
  auth_config | ( close_lock_fds_in_child; curl -sS --fail --max-time 30 -K - -X DELETE "$BASE$path" >/dev/null )
}

# Repo slug for lock files and last-run dirs. Same sanitization for both:
# '/' -> '_', anything outside [A-Za-z0-9_.-] -> '_'.
repo_slug_of() {
  local r="$1"
  ( close_lock_fds_in_child; printf '%s' "$r" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_' )
}

repo_lock_file() {
  local lockdir="${OPENCODE_RUNNER_LOCK_DIR:-${TMPDIR:-/tmp}}"
  printf '%s/remote-opencode-exec-%s.lock' "$lockdir" "$(repo_slug_of "$1")"
}

# Acquire the per-repo flock -n lock. Fails fast (exit 1) when busy. Keeps
# the fd open for the life of the process (lock held until exit).
acquire_repo_lock() {
  local repo="$1" lockfile="${2:-}"
  need_cmd flock
  [ -n "$lockfile" ] || lockfile="$(repo_lock_file "$repo")"
  # shellcheck disable=SC2086
  exec {REMOTE_LOCK_FD}> "$lockfile" || { echo "remote-opencode-exec: cannot open lock $lockfile" >&2; exit 1; }
  if ! flock -n "$REMOTE_LOCK_FD"; then
    echo "remote-opencode-exec: repo busy (lock $lockfile); failing fast" >&2
    exit 1
  fi
}

# Remote concurrency cap (audit-p0 B3 / IDEA-069): OPENCODE_RUNNER_MAX_
# CONCURRENT unset/empty = uncapped (today behavior, per-repo lock only).
# Integer >=1 activates numbered slot lockfiles remote-slot-<i>.lock
# (i=1..N) in the same lock dir as the per-repo locks. 0/negative/
# non-integer -> die 64 fail-closed (validated pre-session by callers,
# and again at acquire). Over-cap refuses exit 1 with a cap message
# distinct from repo-busy; NO waiting/queueing in this runner.
remote_max_concurrent() { # prints normalized cap, empty when uncapped; 64 on invalid
  local v="${OPENCODE_RUNNER_MAX_CONCURRENT:-}"
  [ -n "$v" ] || return 0
  case "$v" in
    *[!0-9]*)
      echo "remote-opencode-exec: invalid OPENCODE_RUNNER_MAX_CONCURRENT '$v' (want integer >=1, or unset for uncapped); refusing fail-closed" >&2
      return 64 ;;
  esac
  v="$(normalize_decimal "$v")"
  if [ "$v" -eq 0 ]; then
    echo "remote-opencode-exec: invalid OPENCODE_RUNNER_MAX_CONCURRENT '$v' (want integer >=1, or unset for uncapped); refusing fail-closed" >&2
    return 64
  fi
  printf '%s' "$v"
}

remote_slot_lock_file() { # <i>
  local lockdir="${OPENCODE_RUNNER_LOCK_DIR:-${TMPDIR:-/tmp}}"
  printf '%s/remote-slot-%s.lock' "$lockdir" "$1"
}

# Acquire AFTER the per-repo lock succeeds (never hold a slot while
# failing repo-busy): try slots in order with flock -n on an fd held
# for process life (same REMOTE_LOCK_FD pattern); first win holds.
# Failed slot fds are closed before trying the next slot.
acquire_remote_slot() {
  local cap="" i=0 lockfile=""
  cap="$(remote_max_concurrent)" || exit 64
  [ -n "$cap" ] || return 0
  need_cmd flock
  for ((i = 1; i <= cap; i++)); do
    lockfile="$(close_lock_fds_in_child; remote_slot_lock_file "$i")"
    exec {REMOTE_SLOT_FD}> "$lockfile" || { echo "remote-opencode-exec: cannot open lock $lockfile" >&2; exit 1; }
    if flock -n "$REMOTE_SLOT_FD"; then
      return 0
    fi
    exec {REMOTE_SLOT_FD}>&-
    REMOTE_SLOT_FD=""
  done
  echo "remote-opencode-exec: remote concurrency cap reached ($cap active); retry" >&2
  exit 1
}

# Dispatch log + last-run state (same columns as opencode-exec.sh).
# State dir resolves dynamically so OPENCODE_EXEC_STATE overrides work even
# when the file was sourced before the override was exported.
dispatch_log_file() {
  local st="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
  printf '%s/dispatch-log.tsv' "$st"
}

log_dispatch() {
  local lane="$1" agent="$2" model="$3" variant="$4" ticket="$5" task_class="$6" reason="${7:-}"
  local vlog="${variant:-}"
  [ -z "$vlog" ] && vlog="-"
  local rlog
  rlog="$(close_lock_fds_in_child; printf '%s' "$reason" | tr '\t' ' ')"
  local logfile
  logfile="$(close_lock_fds_in_child; dispatch_log_file)"
  without_lock_fds mkdir -p "$(close_lock_fds_in_child; dirname "$logfile")"
  if [ ! -f "$logfile" ]; then
    printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\n' >"$logfile"
  fi
  local ts_epoch ts_iso
  ts_epoch="$(close_lock_fds_in_child; date +%s)"
  ts_iso="$(close_lock_fds_in_child; date -u +%FT%TZ)"
  # repo = owner/repo of the target (col 10); dir empty for remote rows.
  # Redact via secret-registry.sh --all, fail closed like opencode-exec.sh
  # secret_redact_all: buffer to temp, never write the raw row on helper
  # failure or empty output for non-empty input. Absent tool = passthrough.
  local _row_tmp _redacted_tmp _rc=0
  _row_tmp="$(close_lock_fds_in_child; mktemp)" || { echo "remote-opencode-exec: secret redaction failed: cannot create temp file" >&2; exit 64; }
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$ts_epoch" "$ts_iso" "$lane" "$agent" "$model" "$vlog" "$ticket" "$task_class" "$rlog" "${REMOTE_LOG_REPO:-}" "" \
    >"$_row_tmp" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot buffer log row" >&2; exit 64; }
  if [ -x "$SCRIPT_DIR/secret-registry.sh" ]; then
    _redacted_tmp="$(close_lock_fds_in_child; mktemp)" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot create temp file" >&2; exit 64; }
    ( close_lock_fds_in_child; "$SCRIPT_DIR/secret-registry.sh" redact --all ) <"$_row_tmp" >"$_redacted_tmp" || _rc=$?
    if [ "$_rc" -ne 0 ] || { [ -s "$_row_tmp" ] && [ ! -s "$_redacted_tmp" ]; }; then
      without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"
      echo "remote-opencode-exec: secret redaction failed (helper exit $_rc); refusing to write dispatch log unredacted" >&2
      exit 64
    fi
    ( close_lock_fds_in_child; cat "$_redacted_tmp" ) >>"$logfile" || { without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"; echo "remote-opencode-exec: secret redaction failed: cannot write log row" >&2; exit 64; }
    without_lock_fds rm -f "$_row_tmp" "$_redacted_tmp"
  else
    ( close_lock_fds_in_child; cat "$_row_tmp" ) >>"$logfile" || { without_lock_fds rm -f "$_row_tmp"; echo "remote-opencode-exec: cannot write log row" >&2; exit 64; }
    without_lock_fds rm -f "$_row_tmp"
  fi
}

write_last_run() {
  local ticket="$1" sid="$2" lane="$3" agent="$4" model="$5" variant="$6" dir="$7" task_class="${8:-build}"
  local vlog="${variant:-}"
  [ -z "$vlog" ] && vlog="-"
  local st="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
  local slug tdir
  slug="$(close_lock_fds_in_child; repo_slug_of "$ticket")"
  tdir="$st/$slug"
  without_lock_fds mkdir -p "$tdir"
  printf 'lane=%s agent=%s model=%s variant=%s dir=%s ticket=%s session=%s task_class=%s\n' \
    "$lane" "$agent" "$model" "$vlog" "$dir" "$ticket" "$sid" "$task_class" \
    >"$tdir/last-run.txt"
}

# POST the model override after a session create. Never touches the
# session-create body. Exits 64 on a value without a slash.
set_session_model() {
  local sid="$1" m="$2" v="${3:-}"
  case "$m" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$m')" >&2; exit 64 ;;
  esac
  local body
  body="$(close_lock_fds_in_child; model_body_of "$m" "$v")" || exit 64
  api_post "/api/session/$sid/model" "$body" 30 >/dev/null
}

send_prompt() {
  local sid="$1" text="$2"
  local body
  body="$(close_lock_fds_in_child; prompt_body_of "$text")"
  api_post "/api/session/$sid/prompt" "$body" 60 >/dev/null
}

# Poll GET message until a COMPLETE assistant reply is non-empty or the given
# timeout elapses. Returns 0 on reply, 1 on timeout, 2 when a permission or
# question request pends (prints session + request ids, never auto-approves).
# Timeout defaults to WAIT_TIMEOUT for direct calls.
poll_for_reply() {
  local sid="$1" timeout="${2:-$WAIT_TIMEOUT}"
  timeout="$(close_lock_fds_in_child; effective_timeout_for "$timeout")"
  local start now elapsed msg poll_sleep="$POLL_INTERVAL"
  case "$poll_sleep" in
    ''|*[!0-9]*) ;;
    *) poll_sleep="$(close_lock_fds_in_child; normalize_decimal "$poll_sleep")" ;;
  esac
  start="$(close_lock_fds_in_child; date +%s)"
  while true; do
    if ! check_blocked_requests "$sid"; then
      return 2
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" 2>/dev/null | last_assistant_text || true)"
    [ -n "$msg" ] && return 0
    now="$(close_lock_fds_in_child; date +%s)"
    elapsed=$((now - start))
    [ "$elapsed" -ge "$timeout" ] && return 1
    without_lock_fds sleep "$poll_sleep"
  done
}

wait_session() {
  local sid="$1"
  # Single deadline for fast path + poll: WAIT_TIMEOUT bounds the total, not
  # each phase. The wait POST is only a fast-path hint: it can return 200
  # while only an intermediate tool-calls message exists, before the final
  # stop text lands. So after the wait POST (success or failure), always
  # poll with the remaining time until a COMPLETE assistant reply is
  # non-empty. Never trust wait 200 as final.
  local start now elapsed remaining eff code=0
  # Hard max session age (G6): the single deadline is capped at
  # OPENCODE_RUNNER_MAX_SESSION_SEC (default 3600) even if the caller
  # timeout is larger.
  eff="$(close_lock_fds_in_child; effective_timeout_for "$WAIT_TIMEOUT")"
  start="$(close_lock_fds_in_child; date +%s)"
  now="$(close_lock_fds_in_child; date +%s)"
  elapsed=$((now - start))
  remaining=$((eff - elapsed))
  if [ "$remaining" -gt 0 ]; then
    api_post "/api/experimental/session/$sid/wait" '{}' "$remaining" >/dev/null 2>&1 || true
  fi
  now="$(close_lock_fds_in_child; date +%s)"
  elapsed=$((now - start))
  remaining=$((eff - elapsed))
  [ "$remaining" -lt 0 ] && remaining=0
  poll_for_reply "$sid" "$remaining" || code=$?
  if [ "$code" -eq 2 ]; then
    echo "remote-opencode-exec: aborting blocked session $sid (see request ids above)" >&2
    interrupt_session_and_verify "$sid"
    return 2
  fi
  if [ "$code" -ne 0 ]; then
    interrupt_session_and_verify "$sid"
    echo "remote-opencode-exec: wait timeout polling for assistant reply (session $sid)" >&2
    return 1
  fi
  return 0
}

# Session working diff via V2 /api/vcs/diff
# (location[directory] URL-encoded, mode=working). Prints the concatenated
# data[].patch unified diffs for local git apply. V1 /vcs/diff,
# /vcs/diff/raw, and mode=git are gone.
fetch_diff() {
  local dir="$1"
  auth_config | ( close_lock_fds_in_child; curl -sS --fail --max-time 30 -K - --get \
    --data-urlencode "location[directory]=$dir" --data "mode=working" "$BASE/api/vcs/diff" ) \
    | ( close_lock_fds_in_child; jq -r '.data[]? | .patch // empty' )
}

# Shared fetch body: create session at /workspace, set required model+variant,
# set agent build, prompt fetch-repo, wait, extract the /workspace/... path.
# Used by cmd_fetch and cmd_run (both pass an explicit model; missing exits 64
# upstream). Variant empty means omit.
do_fetch_repo() {
  local repo="$1" ref="${2:-}" model="${3:-}" variant="${4:-}"
  local prompt="Run fetch-repo $repo"
  [ -n "$ref" ] && prompt="$prompt $ref"
  prompt="$prompt and reply with the printed directory path on one line, then a final line exactly SABO_RESULT status=done branch=<current-branch> sha=<full 40-character HEAD SHA from git rev-parse HEAD>; nothing after the final line. If the fetch fails, the final line is instead SABO_RESULT status=blocked reason=<single-token-no-spaces>; nothing after it."
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  local sid msg path parsed pstatus
  sid="$(close_lock_fds_in_child; create_session "/workspace")"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "build"
  send_prompt "$sid" "$prompt"
  wait_session "$sid" || return $?
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  [ -n "$msg" ] || die "fetch: empty assistant reply (session $sid)" 1
  # Marker-gated (G6): fetch consumes the poll result, so status comes
  # only from the strict final line; no marker = transcript hard error.
  if ! parsed="$(require_final_result "$msg" "$sid" "$sid")"; then return 1; fi
  pstatus="$(result_value_of "$parsed" status || true)"
  if [ "$pstatus" = "blocked" ]; then
    printf '%s\n' "$msg" >&2
    echo "remote-opencode-exec: fetch: remote reports blocked ($(result_value_of "$parsed" reason || true)), session $sid" >&2
    return 2
  fi
  path="$(printf '%s' "$msg" | workspace_path_of_text)"
  [ -n "$path" ] || { printf '%s\n' "$msg" >&2; die "fetch: no /workspace path in reply (session $sid)" 1; }
  printf '%s %s' "$sid" "$path"
}

# Shared main-dir prep: session at the clone dir, fixed prep prompt, wait
# for COMPLETE, parse + verify the main checkout path AND the branch.
# Handles the already-attached case via the prompt: on the right branch
# proceed; when clean but on a stale ticket branch, return to BASE before
# attaching; dirty, recorded-base mismatch, BASE-checkout failure, or diverged
# branch finishes with a blocked SABO_RESULT marker (no edits, abort here).
# Returns "<sid> <main-dir>" on stdout.
do_prepare_maindir() {
  local clone_dir="$1" ticket="${2:-}" ref="${3:-}" model="${4:-}" variant="${5:-}"
  maindir_branch_of "$ticket" >/dev/null || return 64
  maindir_ref_check "$ref" >/dev/null || return 64
  local prompt sid msg path branch parsed pstatus
  prompt="$(maindir_prompt_of "$ticket" "$ref")" || return 64
  check_prompt_for_secrets "$prompt" || return 64
  check_prompt_risk "$prompt" || return 64
  sid="$(close_lock_fds_in_child; create_session "$clone_dir")"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "build"
  send_prompt "$sid" "$prompt"
  wait_session "$sid" || return $?
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  [ -n "$msg" ] || die "maindir: empty assistant reply (session $sid)" 1
  # Marker-gated (G6): status and branch come only from the strict final
  # line; prose mentioning blocked elsewhere is ignored. The path still
  # comes from the reply body and is verified exactly as before.
  if ! parsed="$(require_final_result "$msg" "$ticket" "$sid")"; then return 1; fi
  pstatus="$(result_value_of "$parsed" status || true)"
  if [ "$pstatus" = "blocked" ]; then
    printf '%s\n' "$msg" >&2
    echo "remote-opencode-exec: maindir: remote reports blocked ($(result_value_of "$parsed" reason || true)), no edits made (session $sid)" >&2
    return 2
  fi
  path="$(printf '%s' "$msg" | maindir_path_of_text)"
  [ -n "$path" ] || { printf '%s\n' "$msg" >&2; die "maindir: no main checkout path in reply (session $sid)" 1; }
  branch="$(result_value_of "$parsed" branch || true)"
  [ -n "$branch" ] || { printf '%s\n' "$msg" >&2; die "maindir: no branch in reply (session $sid)" 1; }
  maindir_verify_path "$clone_dir" "$path" || die "maindir: path verification failed (session $sid)" 1
  maindir_verify_branch "$ticket" "$branch" || die "maindir: branch verification failed (session $sid)" 1
  printf '%s %s' "$sid" "$path"
}

# Shared fetch + mandatory main-dir prep. Prints "<sid> <dir>" where sid is
# the last session created (prep session) and dir is the main checkout dir.
# Returns 2 when blocked, otherwise the wait code. Logging stays with the caller.
fetch_prep_dir_of() {
  local repo="$1" ref="$2" ticket="$3" model="$4" variant="$5"
  local out fetch_code=0
  out="$(close_lock_fds_in_child; do_fetch_repo "$repo" "$ref" "$model" "$variant")" || fetch_code=$?
  [ "$fetch_code" -eq 0 ] || return "$fetch_code"
  local wout prep_code=0
  wout="$(close_lock_fds_in_child; do_prepare_maindir "${out#* }" "$ticket" "$ref" "$model" "$variant")" || prep_code=$?
  [ "$prep_code" -eq 0 ] || return "$prep_code"
  printf '%s' "$wout"
}

cmd_health() {
  load_password
  need_cmd curl
  if api_get "/api/session" >/dev/null 2>&1; then
    echo "ok $BASE"
  else
    echo "remote-opencode-exec: health failed: unreachable or unauthorized: $BASE" >&2
    exit 1
  fi
}

cmd_fetch() {
  [ "$#" -ge 1 ] || { usage >&2; exit 64; }
  local repo="$1"; shift
  REMOTE_LOG_REPO="$repo"
  REMOTE_CONFIRM_REPO="$repo"
  local ref="" model="${OPENCODE_RUNNER_MODEL:-}" variant_flag=""
  # Optional ref: next positional that does not start with '-'.
  if [ "$#" -ge 1 ]; then
    case "$1" in
      -*) ;;
      *) ref="$1"; shift ;;
    esac
  fi
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --model) model="${2:?--model needs a value}"; shift 2 ;;
      --model=*) model="${1#--model=}"; shift ;;
      --variant) variant_flag="${2:?--variant needs a value}"; shift 2 ;;
      --variant=*) variant_flag="${1#--variant=}"; shift ;;
      --owner-confirmation) REMOTE_OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
      --owner-confirmation=*) REMOTE_OWNER_CONFIRMATION="${1#--owner-confirmation=}"; shift ;;
      -h|--help) usage; exit 0 ;;
      -*) echo "remote-opencode-exec: unknown flag $1" >&2; exit 64 ;;
      *) echo "remote-opencode-exec: unexpected arg $1" >&2; exit 64 ;;
    esac
  done
  case "$repo" in
    */*) ;;
    *) die "fetch needs <owner/repo>" 64 ;;
  esac
  [ -n "$model" ] || { echo "remote-opencode-exec: fetch needs --model providerID/id (or OPENCODE_RUNNER_MODEL)" >&2; exit 64; }
  case "$model" in
    */*) ;;
    *) echo "remote-opencode-exec: --model needs providerID/id (got '$model')" >&2; exit 64 ;;
  esac
  check_model_allowed "$model" || exit 64
  local variant
  variant="$(resolve_variant "$variant_flag" "")"
  check_prompt_for_secrets "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  check_prompt_risk "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  remote_max_concurrent >/dev/null || exit 64
  acquire_repo_lock "$repo"
  acquire_remote_slot
  load_password
  need_cmd curl; need_cmd jq; need_cmd flock
  local path sid out fetch_code=0
  out="$(close_lock_fds_in_child; do_fetch_repo "$repo" "$ref" "$model" "$variant")" || fetch_code=$?
  if [ "$fetch_code" -eq 2 ]; then
    log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" "blocked"
    exit 2
  elif [ "$fetch_code" -ne 0 ]; then
    log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" "timeout"
    exit "$fetch_code"
  fi
  sid="${out%% *}"; path="${out#* }"
  printf '%s\n' "$path"
  log_dispatch "fetch" "build" "$model" "$variant" "$repo" "fetch" ""
  write_last_run "$repo" "$sid" "fetch" "build" "$model" "$variant" "$path" "fetch"
}

cmd_run() {
  [ "$#" -ge 1 ] || { usage >&2; exit 64; }
  local repo="$1"; shift
  REMOTE_LOG_REPO="$repo"
  REMOTE_CONFIRM_REPO="$repo"
  local ref="" prompt="" lane="build" model="${OPENCODE_RUNNER_MODEL:-}" variant_flag="" ticket_flag="" architect_reason="" no_push=0 task_class="" task_class_given=0
  # Optional ref: next positional that does not start with '-'.
  if [ "$#" -ge 1 ]; then
    case "$1" in
      -*) ;;
      *) ref="$1"; shift ;;
    esac
  fi
  # Heuristic: a ref that contains '=' or looks like a sentence is the prompt.
  case "$ref" in
    *"="*|*" "*) prompt="$ref"; ref="" ;;
  esac
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --lane) lane="${2:?--lane needs a value}"; shift 2 ;;
      --lane=*) lane="${1#--lane=}"; shift ;;
      --title) [ "$#" -ge 2 ] || { echo "remote-opencode-exec: --title needs a value" >&2; exit 64; }; shift 2 ;; # ignored, never sent
      --title=*) shift ;; # ignored, never sent
      --prompt) prompt="${2:?--prompt needs a value}"; shift 2 ;;
      --prompt=*) prompt="${1#--prompt=}"; shift ;;
      --model) model="${2:?--model needs a value}"; shift 2 ;;
      --model=*) model="${1#--model=}"; shift ;;
      --variant) variant_flag="${2:?--variant needs a value}"; shift 2 ;;
      --variant=*) variant_flag="${1#--variant=}"; shift ;;
      --architect-reason) architect_reason="${2:?--architect-reason needs a value}"; shift 2 ;; # enforced below; never sent
      --architect-reason=*) architect_reason="${1#--architect-reason=}"; shift ;;
      --flagship-reason) architect_reason="${2:?--flagship-reason needs a value}"; shift 2 ;; # alias, same handling
      --flagship-reason=*) architect_reason="${1#--flagship-reason=}"; shift ;;
      --worktree) echo "remote-opencode-exec: --worktree removed by ADR-009 (main-dir prep is mandatory for every run)" >&2; exit 64 ;;
      --no-push) no_push=1; shift ;;
      --ticket) ticket_flag="${2:?--ticket needs a value}"; shift 2 ;;
      --ticket=*) ticket_flag="${1#--ticket=}"; shift ;;
      --task-class) task_class="${2:?--task-class needs a value}"; task_class_given=1; shift 2 ;;
      --task-class=*) task_class="${1#--task-class=}"; task_class_given=1; shift ;;
      --owner-confirmation) REMOTE_OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
      --owner-confirmation=*) REMOTE_OWNER_CONFIRMATION="${1#--owner-confirmation=}"; shift ;;
      --) shift; prompt="$*"; break ;;
      -h|--help) usage; exit 0 ;;
      -*) echo "remote-opencode-exec: unknown flag $1" >&2; exit 64 ;;
      *) prompt="$*"; break ;;
    esac
  done
  case "$lane" in
    build|build-fallback|audits|audits-fallback|architect|architect-fallback) ;;
    *) echo "remote-opencode-exec: remote allows build/build-fallback plus the read-only audits/architect lanes (lane=$lane); review/planning/decisions stay local (scripts/opencode-exec.sh --lane review)" >&2; exit 64 ;;
  esac
  case "$repo" in
    */*) ;;
    *) die "run needs <owner/repo>" 64 ;;
  esac
  [ -n "$prompt" ] || die "run needs a prompt (--prompt <text> or -- <text>)" 64
  [ -n "$model" ] || { echo "remote-opencode-exec: run needs --model providerID/id (or OPENCODE_RUNNER_MODEL)" >&2; exit 64; }
  # check_model_allowed covers the providerID/id shape check (dispatch-rules.sh).
  check_model_allowed "$model" || exit 64
  dr_reason_cntrl_ok "remote-opencode-exec:" "$architect_reason" || exit 64
  NEEDS_REASON="$(dr_needs_reason "$lane" "$model")"
  dr_reason_presence_ok "remote-opencode-exec:" remote "$NEEDS_REASON" "$architect_reason" "$lane" "$model" || exit 64
  # Task class (parity with local opencode-exec.sh/dispatch-guard.sh): threaded
  # into the prompt header and every dispatch-log row; defaults preserve the
  # historical rows (build, architecture for architect lanes).
  if [ "$task_class_given" = "0" ]; then
    case "$lane" in
      architect|architect-*) task_class="architecture" ;;
      *) task_class="build" ;;
    esac
  fi
  dr_task_class_ok "remote-opencode-exec:" "$task_class" || exit 64
  dr_flagship_class_ok "remote-opencode-exec:" "$NEEDS_REASON" "$task_class" || exit 64
  # Dispatch-log reason for this run: the architect reason when present (the
  # audit evidence audit-lane-dispatch.sh checks), else the status string.
  remote_run_reason() { # <status-or-empty>
    if [ -n "${architect_reason:-}" ]; then printf '%s' "${architect_reason//$'\t'/ }"; else printf '%s' "$1"; fi
  }
  local lane_file agent lane_variant variant full_prompt
  lane_file="$(lane_file_of "$lane")"
  [ -f "$lane_file" ] || { echo "remote-opencode-exec: unknown lane: $lane (missing $lane_file)" >&2; exit 64; }
  agent="$(lane_agent_of "$lane")"
  [ -n "$agent" ] || agent="build"
  # Read-only lanes always run with the plan agent (edit/bash denied),
  # even when the lane file declares build (architect family does).
  case "$lane" in
    audits|audits-fallback|architect|architect-fallback) agent="plan" ;;
  esac
  case "$agent" in
    build|plan) ;;
    *) echo "remote-opencode-exec: lane $lane has bad agent: $agent" >&2; exit 64 ;;
  esac
  lane_variant="$(lane_variant_of "$lane")"
  variant="$(resolve_variant "$variant_flag" "$lane_variant")"
  # Main-dir prep is mandatory for every run: --ticket required at the
  # wrapper level, not just the guard.
  maindir_branch_of "$ticket_flag" >/dev/null || { echo "remote-opencode-exec: run needs --ticket <short> (main-dir prep is mandatory)" >&2; exit 64; }
  maindir_ref_check "$ref" || exit 64
  local header_ticket="$ticket_flag"
  full_prompt="$(remote_task_prompt_of "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$prompt")" || exit 64
  full_prompt="$full_prompt
Work only in this main checkout directory. Do not stage, commit, or push; leave changes uncommitted (the wrapper scripted-pushes post-session)."
  check_prompt_for_secrets "$prompt" || exit 64
  check_prompt_risk "$prompt" || exit 64
  check_prompt_for_secrets "$full_prompt" || exit 64
  check_prompt_risk "$full_prompt" || exit 64
  check_prompt_for_secrets "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  check_prompt_risk "Run fetch-repo $repo $ref and reply with printed directory" || exit 64
  remote_max_concurrent >/dev/null || exit 64
  acquire_repo_lock "$repo"
  acquire_remote_slot
  load_password
  need_cmd curl; need_cmd jq; need_cmd flock
  local out dir sid msg diff prep_code=0 wait_code=0
  out="$(close_lock_fds_in_child; fetch_prep_dir_of "$repo" "$ref" "$ticket_flag" "$model" "$variant")" || prep_code=$?
  if [ "$prep_code" -eq 2 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    exit 2
  elif [ "$prep_code" -ne 0 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    exit "$prep_code"
  fi
  dir="${out#* }"
  sid="$(close_lock_fds_in_child; create_session "$dir")"
  set_session_model "$sid" "$model" "$variant"
  set_session_agent "$sid" "$agent"
  send_prompt "$sid" "$full_prompt"
  wait_session "$sid" || wait_code=$?
  if [ "$wait_code" -eq 2 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    exit 2
  elif [ "$wait_code" -ne 0 ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    exit "$wait_code"
  fi
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  if [ -z "$msg" ]; then
    local _poll_rc=0
    poll_for_reply "$sid" >/dev/null 2>&1 || _poll_rc=$?
    if [ "$_poll_rc" -eq 1 ] || [ "$_poll_rc" -eq 2 ]; then
      interrupt_session_and_verify "$sid"
    fi
    msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  fi
  if [ -z "$msg" ]; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason timeout)"
    die "run: empty assistant reply (session $sid)" 1
  fi
  printf '%s\n' "$msg"
  # Run diff is best-effort-with-warning (unlike review-handoff, which
  # is fail-closed): a fetch_diff failure warns loudly naming session +
  # dir and the run continues — except --no-push runs, where the diff
  # IS the deliverable, so failure exits nonzero.
  local diff_rc=0
  diff="$(close_lock_fds_in_child; fetch_diff "$dir" 2>/dev/null)" || diff_rc=$?
  if [ "$diff_rc" -eq 0 ]; then
    printf '\n--- diff (session %s) ---\n' "$sid"
    printf '%s\n' "$diff"
  else
    echo "remote-opencode-exec: WARN: diff unavailable for session $sid dir $dir (fetch_diff exit $diff_rc); continuing best-effort" >&2
    if [ "$no_push" -eq 1 ]; then
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason diff-unavailable)"
      write_last_run "$header_ticket" "$sid" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
      return 1
    fi
  fi
  # Read-only lanes and --no-push stop here (no commit, no push, no PR).
  if [ "$no_push" -eq 1 ] || ! lane_allows_push "$lane"; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "")"
    write_last_run "$header_ticket" "$sid" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
    return 0
  fi
  # Build lanes: finish session (model never commits), then the wrapper
  # scripted-pushes in the local clone, verifies, opens dev PR.
  local summary push_msg push_sha branch parsed_push pstatus_push pr_base pr_head pr_title pr_body pr_url
  summary="$(close_lock_fds_in_child; push_summary_of "$msg" "$ticket_flag")"
  [ -n "$summary" ] || summary="$ticket_flag"
  push_msg="$(close_lock_fds_in_child; do_push_commit "$dir" "$ticket_flag" "$lane" "$model" "$variant" "$summary")" || {
    local push_code=$?
    if [ "$push_code" -eq 2 ]; then
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason blocked)"
    else
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-timeout)"
    fi
    return "$push_code"
  }
  printf '\n--- finish (session %s) ---\n%s\n' "$LAST_PUSH_SID" "$push_msg"
  branch="$(close_lock_fds_in_child; maindir_branch_of "$ticket_flag")"
  # Marker-gated (G6/G7): no strict final line = hard error with the full
  # transcript saved; never a push. Status/branch come only from the
  # marker line (prose ignored); any marker sha is OPTIONAL and IGNORED.
  if ! parsed_push="$(close_lock_fds_in_child; require_final_result "$push_msg" "$ticket_flag" "$LAST_PUSH_SID")"; then
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    return 1
  fi
  pstatus_push="$(result_value_of "$parsed_push" status || true)"
  if [ "$pstatus_push" = "blocked" ] && [ "$(result_value_of "$parsed_push" reason || true)" = "no-changes" ]; then
    printf 'no changes (nothing to push)\n'
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason no-changes)"
    write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
    return 0
  fi
  if [ "$pstatus_push" != "done" ]; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (session $LAST_PUSH_SID, reason=$(result_value_of "$parsed_push" reason || true))" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    return 1
  fi
  # Wrapper branch-name enforcement (not just the prompt text): the
  # marker branch must name opencode/<ticket>. A done marker naming any
  # other branch is blocked here so it can never pass as pushed.
  if [ "$(result_value_of "$parsed_push" branch || true)" != "$branch" ]; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (wrong branch in finish reply, session $LAST_PUSH_SID)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    return 1
  fi
  # Scripted push in the local clone (audit-p0 G7). The pushed sha comes
  # from the helper stdout, NEVER from the marker (marker sha ignored).
  local clone_dir sc_out="" sc_rc=0 sc_err=""
  clone_dir="$(close_lock_fds_in_child; remote_local_clone_dir_of "$dir")"
  sc_err="$(close_lock_fds_in_child; mktemp 2>/dev/null || true)"
  if [ -n "$sc_err" ]; then
    sc_out="$(close_lock_fds_in_child; scripted_remote_push "$clone_dir" "$branch" "$ticket_flag" "$(close_lock_fds_in_child; scripted_commit_message_of "$lane" "$ticket_flag")" 2>"$sc_err")" || sc_rc=$?
    without_lock_fds cat "$sc_err" >&2 2>/dev/null || true
    without_lock_fds rm -f "$sc_err"
  else
    sc_out="$(close_lock_fds_in_child; scripted_remote_push "$clone_dir" "$branch" "$ticket_flag" "$(close_lock_fds_in_child; scripted_commit_message_of "$lane" "$ticket_flag")")" || sc_rc=$?
  fi
  push_sha="$sc_out"
  case "$sc_rc" in
    0) ;;
    10)
      printf 'no changes (nothing to push)\n'
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason no-changes)"
      write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
      return 0 ;;
    21)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: BLOCKED push (credential-blocked, session $LAST_PUSH_SID, clone $clone_dir; a range-scan block leaves its local commit unpushed in the clone); session reply preserved above and in log" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      return 1 ;;
    22)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: BLOCKED push (wrong branch, scripted commit refused branch in clone $clone_dir, session $LAST_PUSH_SID)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      return 1 ;;
    23)
      echo "remote-opencode-exec: ERROR push failed (session $LAST_PUSH_SID): local commit ${push_sha:-unknown} on $branch in $clone_dir exists and is not pushed" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "push-failed ${push_sha:-unknown}")"
      return 1 ;;
    *)
      printf '%s\n' "$push_msg" >&2
      echo "remote-opencode-exec: ERROR scripted push failed (exit $sc_rc, session $LAST_PUSH_SID, clone $clone_dir)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      return 1 ;;
  esac
  # Remote verification: the scripted pushed SHA must equal
  # refs/heads/<branch> on origin. A stale/old SHA means the push did not land.
  if ! verify_push_sha "$repo" "$branch" "$push_sha"; then
    printf '%s\n' "$push_msg" >&2
    echo "remote-opencode-exec: BLOCKED push (remote ref mismatch for $branch sha $push_sha, session $LAST_PUSH_SID)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    return 1
  fi
  pr_base="dev"
  pr_base_check "$pr_base" || exit 64
  pr_head="$branch"
  pr_title="$(close_lock_fds_in_child; push_title_of "$lane" "$ticket_flag" "$summary")"
  pr_body="Remote $lane build for ticket $ticket_flag (session $sid, finish session $LAST_PUSH_SID; scripted push by wrapper). Branch $branch SHA $push_sha."
  check_prompt_for_secrets "$pr_title $pr_body" || exit 64
  check_prompt_risk "$pr_title $pr_body" || exit 64
  pr_url="$(close_lock_fds_in_child; pr_url_for_head "$repo" "$pr_head" 2>/dev/null || true)"
  if [ -z "$pr_url" ]; then
    local pr_code=0
    pr_url="$(close_lock_fds_in_child; OPENCODE_TICKET="$ticket_flag" OPENCODE_AGENT="$agent" OPENCODE_MODEL="$model" "$SCRIPT_DIR/pr-create.sh" --repo "$repo" --base "$pr_base" --head "$pr_head" --title "$pr_title" --body "$pr_body")" || pr_code=$?
    if [ "$pr_code" -ne 0 ]; then
      echo "remote-opencode-exec: PR creation failed for $pr_head (pr-create exit $pr_code)" >&2
      log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
      return 1
    fi
  fi
  if [ -z "$pr_url" ]; then
    echo "remote-opencode-exec: BLOCKED push (PR creation failed for $pr_head)" >&2
    log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason push-blocked)"
    return 1
  fi
  printf 'branch %s sha %s\nPR %s\n' "$branch" "$push_sha" "$pr_url"
  log_dispatch "$lane" "$agent" "$model" "$variant" "$header_ticket" "$task_class" "$(remote_run_reason "pushed $push_sha $pr_url")"
  write_last_run "$header_ticket" "$LAST_PUSH_SID" "$lane" "$agent" "$model" "$variant" "$dir" "$task_class"
}

cmd_review_handoff() {
  [ "$#" -ge 2 ] || { echo "remote-opencode-exec: review-handoff needs <session-id> <directory>" >&2; exit 64; }
  local sid="$1" dir="$2"
  [ -n "$sid" ] || { echo "remote-opencode-exec: review-handoff needs <session-id>" >&2; exit 64; }
  # Accept a /workspace/... main checkout dir; strip one trailing slash.
  dir="${dir%/}"
  [ -n "$dir" ] || { echo "remote-opencode-exec: review-handoff needs <directory>" >&2; exit 64; }
  case "$dir" in
    /workspace/*) ;;
    *) echo "remote-opencode-exec: review-handoff directory must be a /workspace/... path (got '$dir')" >&2; exit 64 ;;
  esac
  load_password
  need_cmd curl; need_cmd jq
  local msg raw
  msg="$(close_lock_fds_in_child; api_get "/api/session/$sid/message?order=desc&limit=10" | last_assistant_text)"
  [ -n "$msg" ] || die "review-handoff: empty assistant reply (session $sid)" 1
  printf '=== final (session %s) ===\n%s\n' "$sid" "$msg"
  if raw="$(fetch_diff "$dir" 2>/dev/null)"; then
    printf '\n=== diff (session %s) ===\n%s\n' "$sid" "$raw"
  else
    # Fail closed (productize review fix4): the final reply above is
    # printed first for diagnosis, but a handoff without its diff is not
    # a success - exit nonzero naming session+dir and do NOT print the
    # local-apply template as if handing off a usable diff.
    echo "remote-opencode-exec: diff unavailable for $dir (session $sid)" >&2
    return 1
  fi
  cat <<EOF

--- local apply (run these yourself; this command never applies/merges) ---
git apply -p1 <<'DIFF'
# (paste the diff above here)
DIFF
--- local review (read-only plan agent) ---
scripts/opencode-exec.sh --lane review --ticket <short> --dir <main-dir> --task-class review -- "review session $sid in $dir"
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
