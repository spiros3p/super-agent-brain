#!/usr/bin/env bash
# remote-api.sh - sourced library: runner config/URL gate, auth + curl
# transport, session create/poll/wait/interrupt, permission/form gates and
# replies, SABO_RESULT marker parsing, and per-repo/slot lock helpers.
# Sourced by remote-opencode-exec.sh (entry sets SCRIPT_DIR/ROOT and sources
# the other remote-* libs first; all libs share one shell process, so lock
# FDs, globals and traps/helpers resolve across libs at call time).
# Sourcing runs the original entry init: BASE + URL validation, env-file
# globals, WAIT_TIMEOUT/POLL_INTERVAL normalization, lock-FD globals.
# shellcheck disable=SC2154 # SCRIPT_DIR/ROOT set by the entry before sourcing
# shellcheck disable=SC2034 # globals assigned here are consumed by sibling remote-* libs (one shell process)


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


validate_runner_url "$BASE"
RUNNER_USER="opencode"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
ENV_FILE="${OPENCODE_RUNNER_ENV:-$HOME/.config/$WORKSPACE_SLUG/opencode-runner.env}"
RUNNER_PASS=""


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


# Interrupt a running remote session (audit-p0 G6 / P0-4, E2). Same curl
# auth conventions as every api_post call site; body {} per runner API.
api_interrupt_session() {
  local sid="${1:-}"
  [ -n "$sid" ] || return 1
  api_post "/api/session/$sid/interrupt" '{}' 30 >/dev/null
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


create_session() {
  local dir="$1"
  local body sid
  body="$(close_lock_fds_in_child; session_body_of "$dir")"
  sid="$(close_lock_fds_in_child; api_post "/api/session" "$body" 60 | session_id_of)"
  [ -n "$sid" ] || { echo "remote-opencode-exec: session create returned no id" >&2; exit 1; }
  printf '%s' "$sid"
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
