#!/usr/bin/env bash
# Local executor mode: opencode-web STOPPED via supervisor, local executor is
# ephemeral `opencode run`. code-server is not touched by this script
# (status read only). Remote allows build plus read-only audits/architect.
# Never starts opencode-web. Never touches code-server (status read only).
# Supervisor command (audit-p0 A2): SUPERVISOR_CMD from scripts/workspace.conf
# (commented-form key via conf-lib conf_value; env SUPERVISOR_CMD overrides
# for tests/operators). Unset = plain supervisorctl resolved via PATH; no
# privilege escalation is baked in — hosts needing it configure the full
# command argv in workspace.conf (see the template there). The configured
# value is split into argv with read -a (no eval): whitespace-separated
# tokens only, no quoting supported — a value containing single/double
# quotes is rejected as a config error (svc_state unknown + stderr).
set -euo pipefail

WEB_SVC="opencode-web"
CODE_SVC="code-server"

# Pure-bash path derivation (no external dirname): restricted-PATH callers
# (tests with stub bins only) must still resolve the script dir.
_em_src="${BASH_SOURCE[0]}"
case "$_em_src" in
  */*) _em_dir="${_em_src%/*}" ;;
  *) _em_dir="." ;;
esac
SCRIPT_DIR="$(cd "$_em_dir" && pwd)"
ROOT="${EXECUTOR_MODE_ROOT:-${SCRIPT_DIR%/*}}"
[ -n "$ROOT" ] || ROOT="/"
# shellcheck source=conf-lib.sh
if [ -r "$SCRIPT_DIR/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/conf-lib.sh"
fi
SUPERVISOR_CMD_RAW=""
if command -v conf_value >/dev/null 2>&1; then
  SUPERVISOR_CMD_RAW="$(conf_value "$ROOT/scripts/workspace.conf" SUPERVISOR_CMD || true)"
fi
[ -n "${SUPERVISOR_CMD:-}" ] && SUPERVISOR_CMD_RAW="$SUPERVISOR_CMD"
[ -n "$SUPERVISOR_CMD_RAW" ] || SUPERVISOR_CMD_RAW="supervisorctl"
SUPERVISOR_CMD_QUOTE_ERROR=0
case "$SUPERVISOR_CMD_RAW" in
  *"'"*|*'"'*)
    SUPERVISOR_CMD_QUOTE_ERROR=1
    echo "executor-mode: config error: SUPERVISOR_CMD contains unsupported quotes; quoting is not supported (whitespace-separated tokens only, no quoting)" >&2
    ;;
esac
read -r -a SUPERVISOR_ARGV <<<"$SUPERVISOR_CMD_RAW"
[ "${#SUPERVISOR_ARGV[@]}" -gt 0 ] || SUPERVISOR_ARGV=(supervisorctl)

usage() {
  cat <<'EOF'
usage: executor-mode.sh <status|ensure-local|stop-local>
  status       JSON: {"web":"running|stopped|unknown","local_runs":N|"unknown","code_server":"running|stopped|unknown"} (code_server read only, never touched)
  ensure-local stop opencode-web via the configured supervisor command if running; verify stopped; never start;
                never kills active opencode run; exit nonzero if still running or unknown
  stop-local   refuse if opencode run active or run count unknown (no force kill); else stop web if running
EOF
}

sup_status_line() { # $1 = service -> raw status line; always succeeds (|| true); empty on supervisor failure
  # Real supervisorctl status exits 3 for STOPPED/EXITED/FATAL but still
  # prints the state line, so judge by the line, never by the exit code.
  "${SUPERVISOR_ARGV[@]}" status "$1" 2>/dev/null || true
}

svc_state() { # $1 = service -> running|stopped|unknown (fail closed; empty/denied/STARTING/BACKOFF/UNKNOWN -> unknown)
  if [ "${SUPERVISOR_CMD_QUOTE_ERROR:-0}" -eq 1 ]; then
    printf 'unknown'
    return 0
  fi
  local sup0="${SUPERVISOR_ARGV[0]:-supervisorctl}"
  case "$sup0" in
    */*)
      if [ ! -x "$sup0" ]; then
        printf 'unknown'
        return 0
      fi
      ;;
    *)
      if ! command -v "$sup0" >/dev/null 2>&1; then
        printf 'unknown'
        return 0
      fi
      ;;
  esac
  local line
  line="$(sup_status_line "$1")"
  if [ -z "$line" ]; then
    printf 'unknown'
    return 0
  fi
  if printf '%s' "$line" | grep -q "RUNNING"; then
    printf 'running'
    return 0
  fi
  if printf '%s' "$line" | grep -Eq "STOPPED|EXITED|FATAL|no such process"; then
    printf 'stopped'
    return 0
  fi
  # STARTING/BACKOFF/UNKNOWN and anything else -> unknown (fail closed).
  printf 'unknown'
}

local_runs_count() { # prints count; fails closed (nonzero) if pgrep missing or errors
  if ! command -v pgrep >/dev/null 2>&1; then
    echo "executor-mode: pgrep missing; refusing" >&2
    return 1
  fi
  local out rc
  out="$(pgrep -f "opencode run" 2>/dev/null)"; rc=$?
  if [ "$rc" -eq 0 ]; then
    printf '%s\n' "$out" | wc -l | tr -d ' '
    return 0
  elif [ "$rc" -eq 1 ]; then
    printf '0'
    return 0
  else
    echo "executor-mode: pgrep failed (rc=$rc); refusing" >&2
    return 1
  fi
}

cmd_status() {
  local web runs code runs_json
  web="$(svc_state "$WEB_SVC")"
  if ! runs="$(local_runs_count)"; then
    runs="unknown"
  fi
  code="$(svc_state "$CODE_SVC")"
  if [ "$runs" = "unknown" ]; then
    runs_json='"unknown"'
  else
    runs_json="$runs"
  fi
  printf '{"web":"%s","local_runs":%s,"code_server":"%s"}\n' "$web" "$runs_json" "$code"
}

web_stop_if_running() {
  local before
  before="$(svc_state "$WEB_SVC")"
  if [ "$before" = "stopped" ]; then
    return 0
  fi
  if [ "$before" = "unknown" ]; then
    echo "executor-mode: cannot determine $WEB_SVC supervisor state (unknown); refusing to stop" >&2
    return 1
  fi
  "${SUPERVISOR_ARGV[@]}" stop "$WEB_SVC" >/dev/null 2>&1 || true
  local after
  after="$(svc_state "$WEB_SVC")"
  if [ "$after" != "stopped" ]; then
    echo "executor-mode: $WEB_SVC not stopped after stop (state: $after)" >&2
    return 1
  fi
  return 0
}

cmd_ensure_local() {
  # Do not kill active runs; only ensure the web service is stopped.
  web_stop_if_running
}

cmd_stop_local() {
  local runs
  if ! runs="$(local_runs_count)"; then
    echo "executor-mode: refuse stop-local with unknown opencode run count; no force kill" >&2
    return 1
  fi
  if [ "$runs" -gt 0 ] 2>/dev/null; then
    echo "executor-mode: refuse stop-local with $runs active opencode run(s); no force kill" >&2
    return 1
  fi
  web_stop_if_running
}

[ "$#" -ge 1 ] || { usage >&2; exit 64; }
case "$1" in
  status) cmd_status ;;
  ensure-local) cmd_ensure_local ;;
  stop-local) cmd_stop_local ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 64 ;;
esac
