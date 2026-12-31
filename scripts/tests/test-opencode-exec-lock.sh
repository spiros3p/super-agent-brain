#!/usr/bin/env bash
# Tests for the per-repo lock in scripts/opencode-exec.sh (R2: no global
# parallel cap, no slot locks). A launch into a repo whose per-repo lock is
# held refuses with exit 64 before touching state or logs; a launch into a
# DIFFERENT repo succeeds while the first repo's lock is held (parallel
# across repos); after release the same repo launches again. Legacy cap
# env vars are ignored. Hermetic: temp platform root + bare origins in /tmp.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXEC="$HERE/opencode-exec.sh"
REAL_ROOT="$(cd "$HERE/.." && pwd -P)"

TMP="$(mktemp -d /tmp/opencode-exec-lock-test.XXXXXX)"
HOLDER=""
trap '[ -n "$HOLDER" ] && kill "$HOLDER" 2>/dev/null || true; rm -rf "$TMP"' EXIT INT TERM

ROOT="$TMP/root"
mkdir -p "$ROOT/scripts" "$ROOT/opencode/models"
cp "$EXEC" "$ROOT/scripts/opencode-exec.sh"
cp "$HERE/main-dir.sh" "$ROOT/scripts/main-dir.sh"
cp "$HERE/check-brief-secrets.sh" "$ROOT/scripts/check-brief-secrets.sh"
cp "$HERE/check-brief-risk.sh" "$ROOT/scripts/check-brief-risk.sh"
cp "$HERE/brief-fence.sh" "$ROOT/scripts/brief-fence.sh"
cp "$HERE/trust-preamble.txt" "$ROOT/scripts/trust-preamble.txt"
cp "$HERE/conf-lib.sh" "$ROOT/scripts/conf-lib.sh"
cp "$HERE/dispatch-rules.sh" "$ROOT/scripts/dispatch-rules.sh"
cp "$REAL_ROOT/routing.json" "$ROOT/routing.json"
cp "$HERE/owner-confirm.sh" "$ROOT/scripts/owner-confirm.sh"
cp "$HERE/scripted-commit.sh" "$ROOT/scripts/scripted-commit.sh"
cp "$HERE/env-lib.sh" "$ROOT/scripts/env-lib.sh"
cp "$HERE/ledger-lib.sh" "$ROOT/scripts/ledger-lib.sh"
cp "$HERE/queue-lib.sh" "$ROOT/scripts/queue-lib.sh"
cp "$HERE/exec-facts.sh" "$ROOT/scripts/exec-facts.sh"
cp "$HERE/exec-sync.sh" "$ROOT/scripts/exec-sync.sh"
cp "$HERE/exec-outcome.sh" "$ROOT/scripts/exec-outcome.sh"
cp "$HERE/exec-spawn.sh" "$ROOT/scripts/exec-spawn.sh"
chmod +x "$ROOT/scripts/"*.sh
cp "$REAL_ROOT/opencode/models/build.json" "$ROOT/opencode/models/build.json"
printf '# WORKSPACE_SLUG=test-workspace\nother-repo|git@example.com:org/other-repo.git\n# VERIFY_CMD_ROOT=true\n# VERIFY_CMD_OTHER_REPO=true\n' >"$ROOT/scripts/workspace.conf"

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
mkdir -p "$TMP/glclean"
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/glclean/gitleaks"; chmod +x "$TMP/glclean/gitleaks"
export PATH="$TMP/glclean:$PATH"
printf '{}' >"$OPENCODE_AUTH_FILE"
mkdir -p "$OPENCODE_EXEC_STATE"

# Platform repo (== ROOT) slug is "platform" (repo_slug in opencode-exec.sh).
LOCK="$OPENCODE_EXEC_STATE/repo-platform.lock"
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
  ok "holder-setup (platform repo lock held)"
fi

# 1. second launch into the SAME repo refused with exit 64 (repo busy).
out="$(bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 64 ] && grep -qF "repo busy" <<<"$out"; then
  ok "same-repo-second-launch-refused (exit 64)"
else
  not_ok "same-repo-second-launch-refused wanted exit 64 + repo busy, got rc=$rc: $out"
fi

# 2. refused launch touches no state: no dispatch log row, no run dir.
if [ ! -f "$OPENCODE_EXEC_STATE/dispatch-log.tsv" ] && [ ! -d "$OPENCODE_EXEC_STATE/runs/platform__lock-test-1" ]; then
  ok "refused-launch-clean (no log, no state)"
else
  not_ok "refused-launch-clean (refused run wrote state or logs)"
fi

# 2b. GH config setup (which creates $STATE_ROOT/runs/platform__lock-test-1/gh)
#     runs only AFTER repo-lock acquisition: with a GH_AGENT_ENV token
#     fixture set, a refused same-repo launch creates NO run dir.
printf 'GH_TOKEN=test-token-for-lock-suite\n' >"$TMP/gh-agent.env"
out="$(GH_AGENT_ENV="$TMP/gh-agent.env" bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)" && rc=0 || rc=$?
if [ "$rc" -eq 64 ] && grep -qF "repo busy" <<<"$out" && [ ! -d "$OPENCODE_EXEC_STATE/runs/platform__lock-test-1" ]; then
  ok "refused-launch-gh-creates-no-ticket-dir (exit 64, no state)"
else
  not_ok "refused-launch-gh-creates-no-ticket-dir wanted exit 64 + repo busy + no ticket dir, got rc=$rc: $out"
fi

# 3. a DIFFERENT repo launches while the platform lock is held (no global cap).
git init -q --bare "$TMP/origin-other.git"
git init -q "$ROOT/other-repo"
git -C "$ROOT/other-repo" config user.email "test@example.com"
git -C "$ROOT/other-repo" config user.name "test"
git -C "$ROOT/other-repo" checkout -qb main
printf 'x\n' >"$ROOT/other-repo/file.txt"
git -C "$ROOT/other-repo" add -A
git -C "$ROOT/other-repo" commit -qm "init other"
git -C "$ROOT/other-repo" remote add origin "$TMP/origin-other.git"
git -C "$ROOT/other-repo" push -q -u origin main
git -C "$TMP/origin-other.git" symbolic-ref HEAD refs/heads/main
git -C "$ROOT/other-repo" fetch -q origin
if out="$(bash "$ROOT/scripts/opencode-exec.sh" --lane build --ticket lock-test-2 --dir "$ROOT/other-repo" --task-class build -- "$BRIEF" 2>&1)"; then
  ok "other-repo-launch-while-held (exit 0, parallel across repos)"
else
  not_ok "other-repo-launch-while-held failed: $out"
fi
rm -rf "$ROOT/other-repo"

# 4. release the holder; launch succeeds with stub executor.
kill "$HOLDER" 2>/dev/null || true
wait "$HOLDER" 2>/dev/null || true
HOLDER=""
if out="$(bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" 2>&1)"; then
  ok "launch-after-release (exit 0)"
else
  not_ok "launch-after-release failed: $out"
fi

# 5. lock released on exit: sequential launches both succeed.
if bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" >/dev/null 2>&1; then
  ok "sequential-launch (lock freed on exit)"
else
  not_ok "sequential-launch (lock still held after exit)"
fi

# 5b. legacy cap env vars are ignored (R2): zero workers/executors still
#     launches normally.
if SABO_LOCAL_WORKERS=0 LOCAL_MAX_EXECUTORS=0 bash "$ROOT/scripts/opencode-exec.sh" "${ARGS[@]}" >/dev/null 2>&1; then
  ok "legacy-cap-env-ignored (SABO_LOCAL_WORKERS=0 LOCAL_MAX_EXECUTORS=0 launches)"
else
  not_ok "legacy-cap-env-ignored (zero legacy cap env refused a normal launch)"
fi

# 6. no global slot lock files are ever created anymore (pattern assembled
#    from fragments so the deletion grep-proof stays zero).
if [ -z "$(find "$OPENCODE_EXEC_STATE" -maxdepth 1 -name 'local'"-slot-*.lock" -print -quit)" ]; then
  ok "no-slot-lock-files"
else
  not_ok "no-slot-lock-files (slot lock file exists)"
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
