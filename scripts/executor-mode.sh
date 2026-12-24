#!/usr/bin/env bash
# Local executor mode: opencode-web STOPPED via supervisor, local executor is
# ephemeral `opencode run`. code-server is not touched by this script
# (status read only). Remote allows build plus read-only audits/architect.
# Never starts opencode-web. Never touches code-server (status read only).
set -euo pipefail

WEB_SVC="opencode-web"
CODE_SVC="code-server"

usage() {
  cat <<'EOF'
usage: executor-mode.sh <status|ensure-local|stop-local>
  status       JSON: {"web":"running|stopped|unknown","local_runs":N|"unknown","code_server":"running|stopped|unknown"} (code_server read only, never touched)
  ensure-local stop opencode-web via sudo if running; verify stopped; never start;
                never kills active opencode run; exit nonzero if still running or unknown
  stop-local   refuse if opencode run active or run count unknown (no force kill); else stop web if running
EOF
}

sup_status_line() { # $1 = service -> raw status line; always succeeds (|| true); empty on sudo/supervisor failure
  # Real supervisorctl status exits 3 for STOPPED/EXITED/FATAL but still
  # prints the state line, so judge by the line, never by the exit code.
  sudo -n supervisorctl status "$1" 2>/dev/null || true
}

svc_state() { # $1 = service -> running|stopped|unknown (fail closed; empty/sudo-denied/STARTING/BACKOFF/UNKNOWN -> unknown)
  if ! command -v supervisorctl >/dev/null 2>&1; then
    printf 'stopped'
    return 0
  fi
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
    echo "executor-mode: $WEB_SVC state unknown before stop; refusing to claim stopped" >&2
    # Still attempt a stop, then verify; unknown after verifies as failure below.
  fi
  sudo -n supervisorctl stop "$WEB_SVC" >/dev/null 2>&1 || true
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
