#!/usr/bin/env bash
# Offline tests for executor-mode.sh. No supervisor, no pkill. Stub PATH only.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HERE/executor-mode.sh"

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}

STUB="$(mktemp -d)"
trap 'rm -rf "$STUB"' EXIT
mkdir -p "$STUB/bin"
export STUB_STATE="$STUB/state" STUB_LOG="$STUB/calls.log"
mkdir -p "$STUB_STATE"
: >"$STUB_LOG"

# State files: web (RUNNING|STOPPED), code (RUNNING|STOPPED), runs (count).
printf 'RUNNING' >"$STUB_STATE/web"
printf 'STOPPED' >"$STUB_STATE/code"
printf '0' >"$STUB_STATE/runs"

cat >"$STUB/bin/supervisorctl" <<'EOF'
#!/usr/bin/env bash
# stub: logs args, serves state files, stop flips web to STOPPED.
# state files hold full status token: RUNNING|STOPPED|STARTING|EXITED|FATAL|EMPTY
# EMPTY means print nothing (simulates empty supervisor output).
echo "supervisorctl $*" >>"$STUB_LOG"
cmd="${1:-}"; svc="${2:-}"
if [ "$cmd" = "status" ]; then
  case "$svc" in
    opencode-web) s="$(cat "$STUB_STATE/web")" ;;
    code-server) s="$(cat "$STUB_STATE/code")" ;;
    *) s="STOPPED" ;;
  esac
  case "$s" in
    EMPTY) exit 0 ;;
    RUNNING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    STARTING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; case "$s" in STOPPED|EXITED|FATAL) exit 3;; esac ;;
  esac
elif [ "$cmd" = "stop" ]; then
  case "$svc" in
    opencode-web) printf 'STOPPED' >"$STUB_STATE/web"; echo "opencode-web: stopped" ;;
    *) echo "$svc: stopped" ;;
  esac
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"

cat >"$STUB/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
# stub: only handles -f "opencode run"; prints N fake lines or exits 1.
# If $STUB_STATE/pgrep_error exists, exit with that code (simulates pgrep error).
echo "pgrep $*" >>"$STUB_LOG"
if [ -f "$STUB_STATE/pgrep_error" ]; then
  echo "pgrep: stubbed error" >&2
  exit "$(cat "$STUB_STATE/pgrep_error")"
fi
n="$(cat "$STUB_STATE/runs")"
if [ "$n" -gt 0 ] 2>/dev/null; then
  i=0; while [ "$i" -lt "$n" ]; do echo "999$i opencode run -- task $i"; i=$((i+1)); done
  exit 0
fi
exit 1
EOF
chmod +x "$STUB/bin/pgrep"

cat >"$STUB/bin/sudo" <<'EOF'
#!/usr/bin/env bash
# stub: strips -n then execs rest via stub PATH.
# If $STUB_STATE/sudo_deny exists, fail like sudo -n without a password.
echo "sudo $*" >>"$STUB_LOG"
if [ -f "$STUB_STATE/sudo_deny" ]; then
  echo "sudo: a password is required" >&2
  exit 1
fi
if [ "${1:-}" = "-n" ]; then shift; fi
exec "$@"
EOF
chmod +x "$STUB/bin/sudo"

export PATH="$STUB/bin:$PATH"

run_mode() { bash "$BIN" "$@"; }

# 1. status JSON reflects stubs (web running, 2 runs, code stopped).
printf 'RUNNING' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"; printf '2' >"$STUB_STATE/runs"
got="$(run_mode status)"
check "status-json" "$got" '{"web":"running","local_runs":2,"code_server":"stopped"}'

printf 'STOPPED' >"$STUB_STATE/web"; printf 'RUNNING' >"$STUB_STATE/code"; printf '0' >"$STUB_STATE/runs"
got="$(run_mode status)"
check "status-json-2" "$got" '{"web":"stopped","local_runs":0,"code_server":"running"}'

# 2. ensure-local stops running web, never invokes start.
printf 'RUNNING' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-local-exit" "$code" "0"
check "ensure-local-web-stopped" "$(cat "$STUB_STATE/web")" "STOPPED"
case "$(cat "$STUB_LOG")" in
  *"stop opencode-web"*) check "ensure-local-called-stop" "yes" "yes" ;;
  *) check "ensure-local-called-stop" "no" "yes" ;;
esac
case "$(cat "$STUB_LOG")" in
  *" supervisorctl start"*|*" start opencode"*) check "ensure-local-no-start" "invoked-start" "never" ;;
  *) check "ensure-local-no-start" "never" "never" ;;
esac

# 3. ensure-local idempotent: already stopped -> no new stop call.
: >"$STUB_LOG"
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-idempotent-exit" "$code" "0"
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "ensure-idempotent-no-stop" "called-stop" "no-stop"
else
  check "ensure-idempotent-no-stop" "no-stop" "no-stop"
fi

# 4. stop-local refuses active run, does not stop web.
printf 'RUNNING' >"$STUB_STATE/web"; printf '1' >"$STUB_STATE/runs"; : >"$STUB_LOG"
set +e; out="$(run_mode stop-local 2>&1)"; code=$?; set -e
check "stop-local-refuse-exit" "$code" "1"
check "stop-local-web-untouched" "$(cat "$STUB_STATE/web")" "RUNNING"
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "stop-local-no-stop-on-active" "called-stop" "refused"
else
  check "stop-local-no-stop-on-active" "refused" "refused"
fi

# 5. stop-local idempotent when already stopped and no runs.
printf 'STOPPED' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
set +e; run_mode stop-local >/dev/null 2>&1; code=$?; set -e
check "stop-idempotent-exit" "$code" "0"
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "stop-idempotent-no-stop" "called-stop" "no-stop"
else
  check "stop-idempotent-no-stop" "no-stop" "no-stop"
fi

# 6. stop-local stops running web when idle.
printf 'RUNNING' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
set +e; run_mode stop-local >/dev/null 2>&1; code=$?; set -e
check "stop-idle-exit" "$code" "0"
check "stop-idle-web-stopped" "$(cat "$STUB_STATE/web")" "STOPPED"

# 7. ensure-local does not kill active runs (still reported, no kill/pkill).
printf 'RUNNING' >"$STUB_STATE/web"; printf '2' >"$STUB_STATE/runs"; : >"$STUB_LOG"
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-with-runs-exit" "$code" "0"
case "$(cat "$STUB_LOG")" in
  *kill*) check "ensure-no-kill" "killed" "never" ;;
  *) check "ensure-no-kill" "never" "never" ;;
esac
check "ensure-runs-untouched" "$(cat "$STUB_STATE/runs")" "2"

# 8. Static: script never touches code-server beyond status, never starts web.
if grep -Eq "supervisorctl +(start|restart).*(code-server|opencode-web)|supervisorctl +(stop|start|restart) +code-server" "$BIN"; then
  check "static-no-codeserver-touch" "touches" "status-only"
else
  check "static-no-codeserver-touch" "status-only" "status-only"
fi
if grep -Eq "supervisorctl +start" "$BIN"; then
  check "static-no-start" "has-start" "never"
else
  check "static-no-start" "never" "never"
fi
if grep -Eq "(pkill|killall|kill -[0-9A-Z])" "$BIN"; then
  check "static-no-kill" "has-kill" "never"
else
  check "static-no-kill" "never" "never"
fi

# 9. No new flags in exec wrappers (entry + exec-*.sh libs, seam-splits S4).
if grep -q "executor-mode" "$HERE/opencode-exec.sh" "$HERE"/exec-*.sh; then
  check "no-executor-flag-in-wrappers" "found" "absent"
else
  check "no-executor-flag-in-wrappers" "absent" "absent"
fi

# 10. Privilege denied on the configured supervisor command -> status
# unknown, ensure-local nonzero (never claimed stopped). Audit-p0 A2: the
# privileged command is no longer baked in; it is configured here via a
# fixture workspace.conf SUPERVISOR_CMD (so the sudo shim is exercised).
mkdir -p "$STUB/root-priv/scripts"
printf '# SUPERVISOR_CMD=sudo -n supervisorctl\n' >"$STUB/root-priv/scripts/workspace.conf"
rm -f "$STUB_STATE/pgrep_error"
printf 'RUNNING' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
: >"$STUB_STATE/sudo_deny"
export EXECUTOR_MODE_ROOT="$STUB/root-priv"
got="$(run_mode status)"
check "status-sudo-denied-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"unknown"}'
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-sudo-denied-nonzero" "$code" "1"
unset EXECUTOR_MODE_ROOT
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "ensure-sudo-denied-no-stop" "called-stop" "no-stop"
else
  check "ensure-sudo-denied-no-stop" "no-stop" "no-stop"
fi
rm -f "$STUB_STATE/sudo_deny"

# 11. STARTING -> unknown; ensure-local refuses (nonzero, no stop attempted).
printf 'STARTING' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
got="$(run_mode status)"
check "status-starting-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"stopped"}'
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-starting-refuses-nonzero" "$code" "1"
check "ensure-starting-no-stop-state" "$(cat "$STUB_STATE/web")" "STARTING"
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "ensure-starting-no-stop-call" "called-stop" "no-stop"
else
  check "ensure-starting-no-stop-call" "no-stop" "no-stop"
fi
# STARTING that never resolves stays unknown -> nonzero. Simulate sticky STARTING:
printf 'STARTING' >"$STUB_STATE/web"
cat >"$STUB/bin/supervisorctl" <<'EOF'
#!/usr/bin/env bash
echo "supervisorctl $*" >>"$STUB_LOG"
cmd="${1:-}"; svc="${2:-}"
if [ "$cmd" = "status" ]; then
  case "$svc" in
    opencode-web) s="$(cat "$STUB_STATE/web")" ;;
    code-server) s="$(cat "$STUB_STATE/code")" ;;
    *) s="STOPPED" ;;
  esac
  case "$s" in
    EMPTY) exit 0 ;;
    RUNNING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    STARTING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; case "$s" in STOPPED|EXITED|FATAL) exit 3;; esac ;;
  esac
elif [ "$cmd" = "stop" ]; then
  echo "opencode-web: stopped (stub: stays STARTING)" >&2
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"
: >"$STUB_LOG"
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-starting-sticky-nonzero" "$code" "1"
# restore stopping stub
cat >"$STUB/bin/supervisorctl" <<'EOF'
#!/usr/bin/env bash
echo "supervisorctl $*" >>"$STUB_LOG"
cmd="${1:-}"; svc="${2:-}"
if [ "$cmd" = "status" ]; then
  case "$svc" in
    opencode-web) s="$(cat "$STUB_STATE/web")" ;;
    code-server) s="$(cat "$STUB_STATE/code")" ;;
    *) s="STOPPED" ;;
  esac
  case "$s" in
    EMPTY) exit 0 ;;
    RUNNING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    STARTING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; case "$s" in STOPPED|EXITED|FATAL) exit 3;; esac ;;
  esac
elif [ "$cmd" = "stop" ]; then
  case "$svc" in
    opencode-web) printf 'STOPPED' >"$STUB_STATE/web"; echo "opencode-web: stopped" ;;
    *) echo "$svc: stopped" ;;
  esac
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"

# 12. Empty supervisor output that persists -> unknown; ensure-local nonzero.
printf 'EMPTY' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"; printf '0' >"$STUB_STATE/runs"
got="$(run_mode status)"
check "status-empty-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"stopped"}'
cat >"$STUB/bin/supervisorctl" <<'EOF'
#!/usr/bin/env bash
echo "supervisorctl $*" >>"$STUB_LOG"
cmd="${1:-}"; svc="${2:-}"
if [ "$cmd" = "status" ]; then
  case "$svc" in
    opencode-web) s="$(cat "$STUB_STATE/web")" ;;
    code-server) s="$(cat "$STUB_STATE/code")" ;;
    *) s="STOPPED" ;;
  esac
  case "$s" in
    EMPTY) exit 0 ;;
    RUNNING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    STARTING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; case "$s" in STOPPED|EXITED|FATAL) exit 3;; esac ;;
  esac
elif [ "$cmd" = "stop" ]; then
  echo "$svc: stop had no effect (stub: persistent empty output)" >&2
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"
: >"$STUB_LOG"
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-empty-nonzero" "$code" "1"
if grep -q "stop opencode-web" "$STUB_LOG"; then
  check "ensure-empty-no-stop" "called-stop" "no-stop"
else
  check "ensure-empty-no-stop" "no-stop" "no-stop"
fi
# restore stopping stub
cat >"$STUB/bin/supervisorctl" <<'EOF'
#!/usr/bin/env bash
echo "supervisorctl $*" >>"$STUB_LOG"
cmd="${1:-}"; svc="${2:-}"
if [ "$cmd" = "status" ]; then
  case "$svc" in
    opencode-web) s="$(cat "$STUB_STATE/web")" ;;
    code-server) s="$(cat "$STUB_STATE/code")" ;;
    *) s="STOPPED" ;;
  esac
  case "$s" in
    EMPTY) exit 0 ;;
    RUNNING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    STARTING) echo "$svc $s pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; case "$s" in STOPPED|EXITED|FATAL) exit 3;; esac ;;
  esac
elif [ "$cmd" = "stop" ]; then
  case "$svc" in
    opencode-web) printf 'STOPPED' >"$STUB_STATE/web"; echo "opencode-web: stopped" ;;
    *) echo "$svc: stopped" ;;
  esac
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"

# 13. pgrep error -> stop-local refuses nonzero; status reports unknown runs.
printf 'STOPPED' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"
printf '2' >"$STUB_STATE/pgrep_error"; : >"$STUB_LOG"
set +e; out="$(run_mode stop-local 2>&1)"; code=$?; set -e
check "stop-pgrep-error-nonzero" "$code" "1"
got="$(run_mode status)"
check "status-pgrep-error-unknown" "$got" '{"web":"stopped","local_runs":"unknown","code_server":"stopped"}'
rm -f "$STUB_STATE/pgrep_error"

# 14. pgrep missing -> stop-local refuses nonzero.
printf 'STOPPED' >"$STUB_STATE/web"
NOPGREP_DIR="$(mktemp -d)"
trap 'rm -rf "$STUB" "$NOPGREP_DIR"' EXIT
mkdir -p "$NOPGREP_DIR/bin"
# Isolated PATH: every tool the script/stubs need EXCEPT pgrep.
for t in bash cat wc tr grep; do ln -s "$(command -v "$t")" "$NOPGREP_DIR/bin/$t"; done
cat >"$NOPGREP_DIR/bin/sudo" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = "-n" ]; then shift; fi
exec "$@"
EOF
chmod +x "$NOPGREP_DIR/bin/sudo"
cp "$STUB/bin/supervisorctl" "$NOPGREP_DIR/bin/supervisorctl"
chmod +x "$NOPGREP_DIR/bin/supervisorctl"
# PATH with sudo+supervisorctl+coreutils but no pgrep.
set +e
out="$(PATH="$NOPGREP_DIR/bin" STUB_STATE="$STUB_STATE" STUB_LOG="$STUB_LOG" bash "$BIN" stop-local 2>&1)"; code=$?
set -e
check "stop-pgrep-missing-nonzero" "$code" "1"
case "$out" in
  *pgrep*) check "stop-pgrep-missing-msg" "mentions-pgrep" "mentions-pgrep" ;;
  *) check "stop-pgrep-missing-msg" "$out" "mentions-pgrep" ;;
esac

# 14b. supervisorctl missing -> state unknown; ensure-local refuses nonzero.
printf 'STOPPED' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"; printf '0' >"$STUB_STATE/runs"
NOSUP_BIN="$STUB/nosup-bin"
mkdir -p "$NOSUP_BIN"
for t in bash cat wc tr grep; do ln -s "$(command -v "$t")" "$NOSUP_BIN/$t"; done
cp "$STUB/bin/pgrep" "$NOSUP_BIN/pgrep"
cp "$STUB/bin/sudo" "$NOSUP_BIN/sudo"
chmod +x "$NOSUP_BIN/pgrep" "$NOSUP_BIN/sudo"
got="$(PATH="$NOSUP_BIN" STUB_STATE="$STUB_STATE" STUB_LOG="$STUB_LOG" bash "$BIN" status)"
check "status-missing-supervisorctl-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"unknown"}'
set +e
PATH="$NOSUP_BIN" STUB_STATE="$STUB_STATE" STUB_LOG="$STUB_LOG" bash "$BIN" ensure-local >/dev/null 2>&1; code=$?
set -e
check "ensure-missing-supervisorctl-nonzero" "$code" "1"

# 15. EXITED counts as stopped (explicit); BACKOFF counts as unknown.
printf 'EXITED' >"$STUB_STATE/web"; printf '0' >"$STUB_STATE/runs"
got="$(run_mode status)"
check "status-exited-stopped" "$got" '{"web":"stopped","local_runs":0,"code_server":"stopped"}'
printf 'BACKOFF' >"$STUB_STATE/web"
got="$(run_mode status)"
check "status-backoff-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"stopped"}'

# 16. Real supervisorctl exits 3 for STOPPED/FATAL but prints line -> stopped; ensure-local succeeds.
printf 'STOPPED' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"; printf '0' >"$STUB_STATE/runs"; : >"$STUB_LOG"
got="$(run_mode status)"
check "status-stopped-exit3-stopped" "$got" '{"web":"stopped","local_runs":0,"code_server":"stopped"}'
set +e; run_mode ensure-local >/dev/null 2>&1; code=$?; set -e
check "ensure-stopped-exit3-succeeds" "$code" "0"
printf 'FATAL' >"$STUB_STATE/web"
got="$(run_mode status)"
check "status-fatal-exit3-stopped" "$got" '{"web":"stopped","local_runs":0,"code_server":"stopped"}'

printf '\npass=%s fail=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
