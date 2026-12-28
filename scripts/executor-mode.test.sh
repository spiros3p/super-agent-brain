#!/usr/bin/env bash
# Offline tests for scripts/executor-mode.sh: web_stop refuses when the
# pre-stop supervisor state is unknown. The supervisor command comes from a
# SUPERVISOR_CMD fixture in a stub workspace.conf pointing at the shim
# (audit-p0 A2); unset-config cases keep the unknown/refuse behavior.
# Stubs supervisorctl via PATH shim only; no supervisor, no network.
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
mkdir -p "$STUB/bin" "$STUB/state"
export STUB_STATE="$STUB/state" STUB_LOG="$STUB/calls.log"
: >"$STUB_LOG"
printf 'RUNNING' >"$STUB_STATE/web"
printf 'STOPPED' >"$STUB_STATE/code"
printf '0' >"$STUB_STATE/runs"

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
    RUNNING) echo "$svc RUNNING pid 1, uptime 0:00:01" ;;
    *) echo "$svc $s Not started"; exit 3 ;;
  esac
elif [ "$cmd" = "stop" ]; then
  printf 'STOPPED' >"$STUB_STATE/web"
  echo "opencode-web: stopped"
else
  echo "stub supervisorctl: $*" >&2
fi
EOF
chmod +x "$STUB/bin/supervisorctl"

# Config-held supervisor command fixture (audit-p0 A2): workspace.conf in a
# stub root points SUPERVISOR_CMD at the shim. The empty root exercises the
# unset-config default (plain supervisorctl via PATH).
mkdir -p "$STUB/root-conf/scripts" "$STUB/empty-root/scripts"
printf '# SUPERVISOR_CMD=%s\n' "$STUB/bin/supervisorctl" >"$STUB/root-conf/scripts/workspace.conf"
: >"$STUB/empty-root/scripts/workspace.conf"

cat >"$STUB/bin/pgrep" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
chmod +x "$STUB/bin/pgrep"

# Stops go through the configured supervisor command exactly once per
# attempt; count the shim's stop lines.
stop_calls() { grep -c "^supervisorctl stop opencode-web" "$STUB_LOG" || true; }
export EXECUTOR_MODE_ROOT="$STUB/root-conf"

# 1. supervisorctl absent -> state unknown; ensure-local refuses, no stop.
NOSUP_BIN="$STUB/nosup-bin"
mkdir -p "$NOSUP_BIN"
for t in bash cat wc tr grep; do ln -s "$(command -v "$t")" "$NOSUP_BIN/$t"; done
cp "$STUB/bin/pgrep" "$NOSUP_BIN/"
chmod +x "$NOSUP_BIN/pgrep"
: >"$STUB_LOG"
got="$(PATH="$NOSUP_BIN" EXECUTOR_MODE_ROOT="$STUB/empty-root" STUB_STATE="$STUB_STATE" STUB_LOG="$STUB_LOG" bash "$BIN" status)"
check "absent-status-unknown" "$got" '{"web":"unknown","local_runs":0,"code_server":"unknown"}'
set +e
out="$(PATH="$NOSUP_BIN" EXECUTOR_MODE_ROOT="$STUB/empty-root" STUB_STATE="$STUB_STATE" STUB_LOG="$STUB_LOG" bash "$BIN" ensure-local 2>&1)"; code=$?
set -e
check "absent-ensure-refuses-nonzero" "$code" "1"
check "absent-ensure-no-stop-call" "$(stop_calls)" "0"
case "$out" in
  *"cannot determine"*"refusing to stop"*) check "absent-ensure-msg" "refusal" "refusal" ;;
  *) check "absent-ensure-msg" "$out" "refusal" ;;
esac

# 2. Present, already stopped -> success, no stop attempt.
printf 'STOPPED' >"$STUB_STATE/web"; printf 'STOPPED' >"$STUB_STATE/code"
: >"$STUB_LOG"
set +e
PATH="$STUB/bin:$PATH" bash "$BIN" ensure-local >/dev/null 2>&1; code=$?
set -e
check "stopped-ensure-exit" "$code" "0"
check "stopped-ensure-no-stop-call" "$(PATH="$STUB/bin:$PATH" stop_calls)" "0"

# 3. Present, running -> stop invoked exactly once, after-state stopped.
printf 'RUNNING' >"$STUB_STATE/web"
: >"$STUB_LOG"
set +e
PATH="$STUB/bin:$PATH" bash "$BIN" ensure-local >/dev/null 2>&1; code=$?
set -e
check "running-ensure-exit" "$code" "0"
check "running-ensure-stop-once" "$(PATH="$STUB/bin:$PATH" stop_calls)" "1"
check "running-ensure-web-stopped" "$(cat "$STUB_STATE/web")" "STOPPED"

# 4. Quoted SUPERVISOR_CMD rejected: svc unknown + stderr names unsupported quotes.
set +e
got_out="$(SUPERVISOR_CMD="'$STUB/bin/supervisorctl'" PATH="$STUB/bin:$PATH" bash "$BIN" status 2>"$STUB/err")"; code=$?
set -e
check "quoted-status-exit" "$code" "0"
check "quoted-status-unknown" "$got_out" '{"web":"unknown","local_runs":0,"code_server":"unknown"}'
case "$(cat "$STUB/err")" in
  *"unsupported quotes"*) check "quoted-err-names-quotes" "named" "named" ;;
  *) check "quoted-err-names-quotes" "$(cat "$STUB/err")" "named" ;;
esac

printf '\npass=%s fail=%s\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
