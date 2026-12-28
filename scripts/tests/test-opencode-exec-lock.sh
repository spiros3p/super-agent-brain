#!/usr/bin/env bash
# Tests for the local worker slot locks in scripts/opencode-exec.sh.
# A launch while every slot is held must refuse with exit 64 before
# touching state or logs; with N=2 the first held slot falls through to
# slot 2; a launch after release must succeed. N resolves from
# SABO_LOCAL_WORKERS (env) else LOCAL_MAX_EXECUTORS conf else 1.
# Hermetic: runs against a temp platform root + bare origin in /tmp.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXEC="$HERE/opencode-exec.sh"
REAL_ROOT="$(cd "$HERE/.." && pwd -P)"

TMP="$(mktemp -d /tmp/opencode-exec-lock-test.XXXXXX)"
HOLDER=""
HOLDER2=""
trap '[ -n "$HOLDER" ] && kill "$HOLDER" 2>/dev/null || true; [ -n "$HOLDER2" ] && kill "$HOLDER2" 2>/dev/null || true; rm -rf "$TMP"' EXIT INT TERM

ROOT="$TMP/root"
mkdir -p "$ROOT/scripts" "$ROOT/opencode/models"
cp "$EXEC" "$ROOT/scripts/opencode-exec.sh"
cp "$HERE/main-dir.sh" "$ROOT/scripts/main-dir.sh"
cp "$HERE/check-brief-secrets.sh" "$ROOT/scripts/check-brief-secrets.sh"
cp "$HERE/check-brief-risk.sh" "$ROOT/scripts/check-brief-risk.sh"
cp "$HERE/conf-lib.sh" "$ROOT/scripts/conf-lib.sh"
cp "$HERE/dispatch-rules.sh" "$ROOT/scripts/dispatch-rules.sh"
cp "$REAL_ROOT/routing.json" "$ROOT/routing.json"
cp "$HERE/owner-confirm.sh" "$ROOT/scripts/owner-confirm.sh"
cp "$HERE/scripted-commit.sh" "$ROOT/scripts/scripted-commit.sh"
cp "$HERE/env-lib.sh" "$ROOT/scripts/env-lib.sh"
cp "$HERE/ledger-lib.sh" "$ROOT/scripts/ledger-lib.sh"
chmod +x "$ROOT/scripts/"*.sh
cp "$REAL_ROOT/opencode/models/build.json" "$ROOT/opencode/models/build.json"
printf '# WORKSPACE_SLUG=test-workspace\n' >"$ROOT/scripts/workspace.conf"

git init -q --bare "$TMP/origin.git"
git init -q "$ROOT"
git -C "$ROOT" config user.email "test@example.com"
git -C "$ROOT" config user.name "test"
git -C "$ROOT" checkout -qb main
git -C "$ROOT" add -A
git -C "$ROOT" commit -qm "init"
git -C "$ROOT" remote add origin "$TMP/origin.git"
git -C "$ROOT" push -q -u origin main
git -C "$TMP/origin.git" symbolic-ref HEAD refs/heads/main
git -C "$ROOT" fetch -q origin

export OPENCODE_EXEC_ROOT="$ROOT"
export OPENCODE_EXEC_STATE="$TMP/state"
export OPENCODE_AUTH_FILE="$TMP/auth.json"
export OPENCODE_BIN="/bin/true"
printf '{}' >"$OPENCODE_AUTH_FILE"
mkdir -p "$OPENCODE_EXEC_STATE"

LOCK="$OPENCODE_EXEC_STATE/local-slot-1.lock"
LOCK2="$OPENCODE_EXEC_STATE/local-slot-2.lock"
BRIEF="test lock task"
ARGS=(--lane build --ticket lock-test-1 --dir "$ROOT" --task-class build -- "$BRIEF")

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

: >"$LOCK"
rm -f "$LOCK.ready"
bash -c 'exec {H}>>"$0"; flock "$H" || exit 1; : >"$0.ready"; exec sleep 120' "$LOCK" 2>"$TMP/holder.err" &
HOLDER=$!
READY=0
for _ in $(seq 1 50); do
  if [ -f "$LOCK.ready" ]; then READY=1; break; fi
  sleep 0.1
done
if [ "$READY" != "1" ]; then
  not_ok "holder-setup (holder never signalled ready)"
else
  ok "holder-setup (lock held)"
fi

# 1. second launch refused with exit 64 while lock is held.
out="$(bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 64 ] && grep -qF "second local executor denied" <<<"$out"; then
  ok "second-launch-refused (exit 64)"
else
  not_ok "second-launch-refused wanted exit 64 + denial, got rc=$rc: $out"
fi

# 2. refused launch touches no state: no dispatch log row, no ticket dir.
if [ ! -f "$OPENCODE_EXEC_STATE/dispatch-log.tsv" ] && [ ! -d "$OPENCODE_EXEC_STATE/lock-test-1" ]; then
  ok "refused-launch-clean (no log, no state)"
else
  not_ok "refused-launch-clean (refused run wrote state or logs)"
fi

# 2b. N=2: slot 1 held externally -> launch acquires slot 2 and proceeds.
if out="$(SABO_LOCAL_WORKERS=2 bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)"; then
  ok "n2-falls-through-to-slot2 (exit 0)"
else
  not_ok "n2-falls-through-to-slot2 failed: $out"
fi

# 2c. N=2 with both slots held -> refused exit 64 (slot-aware wording).
: >"$LOCK2"
rm -f "$LOCK2.ready"
bash -c 'exec {H}>>"$0"; flock "$H" || exit 1; : >"$0.ready"; exec sleep 120' "$LOCK2" 2>"$TMP/holder2.err" &
HOLDER2=$!
READY=0
for _ in $(seq 1 50); do
  if [ -f "$LOCK2.ready" ]; then READY=1; break; fi
  sleep 0.1
done
if [ "$READY" != "1" ]; then
  not_ok "holder2-setup (slot-2 holder never signalled ready)"
else
  ok "holder2-setup (slot-2 held)"
fi
out="$(SABO_LOCAL_WORKERS=2 bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 64 ] && grep -qF "second local executor denied" <<<"$out" && grep -qF "local slot" <<<"$out"; then
  ok "n2-both-held-refused (exit 64)"
else
  not_ok "n2-both-held-refused wanted exit 64 + slot denial, got rc=$rc: $out"
fi
kill "$HOLDER2" 2>/dev/null || true
wait "$HOLDER2" 2>/dev/null || true
HOLDER2=""

# 3. release the holder; launch succeeds with stub executor.
kill "$HOLDER" 2>/dev/null || true
wait "$HOLDER" 2>/dev/null || true
HOLDER=""
if out="$(bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)"; then
  ok "launch-after-release (exit 0)"
else
  not_ok "launch-after-release failed: $out"
fi

# 4. lock released on exit: sequential launches both succeed.
if bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" >/dev/null 2>&1; then
  ok "sequential-launch (lock freed on exit)"
else
  not_ok "sequential-launch (lock still held after exit)"
fi

# 5. invalid worker counts die 64 fail-closed (non-integer and zero).
for badn in abc 0; do
  out="$(SABO_LOCAL_WORKERS="$badn" bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)" && rc=0 || rc=$?
  if [ "$rc" -eq 64 ] && grep -qF "invalid LOCAL_MAX_EXECUTORS" <<<"$out"; then
    ok "invalid-workers-$badn-refused (exit 64)"
  else
    not_ok "invalid-workers-$badn wanted exit 64 + invalid message, got rc=$rc: $out"
  fi
done

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
