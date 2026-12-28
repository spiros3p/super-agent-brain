#!/usr/bin/env bash
# Offline tests for scripts/ledger-lib.sh (audit-p0 B8, IDEA-066/P1-5 PF3):
# size rotation (generations capped at 3, per-writer header preserved,
# oldest dropped, invalid threshold fails closed), sqlite ticket index
# (schema, hit/miss queries; python3 sqlite3 stub when the CLI is absent),
# reader parity index-vs-fallback on a rotated fixture (review row only
# in .2.gz found both modes), stuck/audit readers across generations,
# local + remote writer integration (rotation + index, invalid env),
# and sqlite3-absent degradation (append+rotate still work, silent skip).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/ledger-lib-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
check_rc() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else not_ok "$1 (got rc=$2 want $3)"; fi
}
expect_rc() { # <name> <want-rc> <cmd...>: run cmd, assert its exit code (set -e safe)
  local _name="$1" _want="$2"; shift 2
  local _rc=0; "$@" || _rc=$?
  check_rc "$_name" "$_rc" "$_want"
}
check_contains() { # <name> <haystack-file> <needle>
  if grep -qF -- "$3" "$2" 2>/dev/null; then ok "$1"; else not_ok "$1 (needle [$3] missing in $2)"; fi
}

# sqlite3 fixture: real CLI when present; else a python3-backed stub with
# the same `sqlite3 <db> <sql>` argv contract (CREATE/INSERT/SELECT 1).
HAVE_SQLITE3=0
if command -v sqlite3 >/dev/null 2>&1; then
  HAVE_SQLITE3=1
  echo "note: real sqlite3 CLI present ($(command -v sqlite3))"
else
  mkdir -p "$TMP/fakebin"
  cat >"$TMP/fakebin/sqlite3" <<'PYEOF'
#!/usr/bin/env python3
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
cur = con.cursor()
for stmt in sys.argv[2].split(";"):
    s = stmt.strip()
    if not s:
        continue
    cur.execute(s)
    if s.lower().startswith("select"):
        for row in cur.fetchall():
            print("|".join("" if c is None else str(c) for c in row))
con.commit(); con.close()
PYEOF
  chmod +x "$TMP/fakebin/sqlite3"
  export PATH="$TMP/fakebin:$PATH"
  echo "note: sqlite3 CLI absent in sandbox; using python3 sqlite3 stub for index tests"
fi

# shellcheck source=ledger-lib.sh
. "$HERE/ledger-lib.sh"
# shellcheck source=role-scope.sh
. "$HERE/role-scope.sh"

HDR12=$'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk'
PAD="$(printf 'x%.0s' $(seq 1 60))"

# --- threshold normalization -------------------------------------------------
v="$(LEDGER_ROTATE_BYTES=0200 ledger_rotate_threshold)"; check_rc "threshold-leading-zeros-decimal" "$v" "200" && [ "$v" = "200" ] || true
if [ "$v" = "200" ]; then ok "threshold-0200-normalized"; else not_ok "threshold-0200-normalized (got $v)"; fi
v="$( (unset LEDGER_ROTATE_BYTES; ledger_rotate_threshold) )"; [ "$v" = "5242880" ] && ok "threshold-default-5MiB" || not_ok "threshold-default-5MiB (got $v)"
for bad in abc 12x -5 "1 0"; do
  if LEDGER_ROTATE_BYTES="$bad" ledger_rotate_threshold >/dev/null 2>"$TMP/thr.err"; then
    not_ok "threshold-invalid-$bad-refused"
  elif [ "$bad" = "abc" ] && grep -qF "LEDGER_ROTATE_BYTES must be a non-negative integer" "$TMP/thr.err"; then
    ok "threshold-invalid-abc-refused"
  else
    ok "threshold-invalid-refused-$bad"
  fi
done

# --- rotation unit (writer pattern: header-if-missing, rotate, append) ----
mkdir -p "$TMP/rot"
LOG="$TMP/rot/dispatch-log.tsv"
export LEDGER_ROTATE_BYTES=200
for i in 1 2 3 4 5 6 7 8; do
  ledger_lock_acquire "$LOG"
  [ -f "$LOG" ] || printf '%s\n' "$HDR12" >"$LOG"
  ledger_rotate_if_needed "$LOG" "$HDR12"
  printf '170000000%s\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\trot-%s\tbuild\t%s\tplatform\t/workspace/x\tLOW\n' "$i" "$i" "$PAD" >>"$LOG"
  ledger_index_upsert "$LOG" "rot-$i" "build" "170000000$i" local
  ledger_lock_release
done
unset LEDGER_ROTATE_BYTES
[ -f "$LOG.1.gz" ] && [ -f "$LOG.2.gz" ] && [ -f "$LOG.3.gz" ] && ok "rotation-generations-1-2-3-exist" || not_ok "rotation-generations-1-2-3-exist"
[ ! -e "$LOG.4.gz" ] && ok "rotation-no-4th-generation" || not_ok "rotation-no-4th-generation"
ledger_rows "$LOG" >"$TMP/rot/rows.tsv"
[ "$(grep -c '^ts_epoch' "$TMP/rot/rows.tsv")" = "1" ] && ok "rotation-single-header-across-generations" || not_ok "rotation-single-header-across-generations"
check_contains "rotation-latest-row-retained" "$TMP/rot/rows.tsv" "rot-8"
if grep -qF "rot-1" "$TMP/rot/rows.tsv"; then not_ok "rotation-oldest-dropped-beyond-3"; else ok "rotation-oldest-dropped-beyond-3"; fi
head -n 1 "$LOG" | grep -qF "risk" && ok "rotation-fresh-header-12col" || not_ok "rotation-fresh-header-12col"
[ -f "$TMP/rot/ledger-index.sqlite3" ] && ok "rotation-writer-index-created" || not_ok "rotation-writer-index-created"
# invalid threshold: rotation refuses (writer dies before append)
printf '%s\n' "$HDR12" >"$TMP/rot/bad.tsv"
printf 'x%.0s' $(seq 1 300) >>"$TMP/rot/bad.tsv"
if LEDGER_ROTATE_BYTES=nope ledger_rotate_if_needed "$TMP/rot/bad.tsv" "$HDR12" 2>/dev/null; then
  not_ok "rotation-invalid-threshold-refuses"
else
  ok "rotation-invalid-threshold-refuses"
fi

# --- index build/query correctness ------------------------------------------
IDXLOG="$TMP/rot/dispatch-log.tsv"
expect_rc "index-has-ticket-hit" 0 ledger_index_has_ticket "$IDXLOG" rot-8
expect_rc "index-has-ticket-miss" 1 ledger_index_has_ticket "$IDXLOG" no-such-ticket
expect_rc "index-pruned-rotated-out-rot-3" 1 ledger_index_has_ticket "$IDXLOG" rot-3
expect_rc "index-has-role-lane-build" 0 ledger_index_has_role_lane "$IDXLOG" rot-8 build
expect_rc "index-has-role-lane-wrong-role" 1 ledger_index_has_role_lane "$IDXLOG" rot-8 designer
expect_rc "index-has-review-build-only-miss" 1 ledger_index_has_review "$IDXLOG" rot-8
ledger_index_upsert "$IDXLOG" rot-3 review 1700000099 remote
expect_rc "index-has-review-hit" 0 ledger_index_has_review "$IDXLOG" rot-3
src="$(python3 -c "import sqlite3;print(sqlite3.connect('$TMP/rot/ledger-index.sqlite3').execute(\"select source from dispatch_rows where ticket='rot-3' and lane='review'\").fetchone()[0])")"
[ "$src" = "remote" ] && ok "index-source-recorded" || not_ok "index-source-recorded (got $src)"
# identical re-upsert is a no-op (UNIQUE + INSERT OR IGNORE)
ledger_index_upsert "$IDXLOG" rot-3 build 1700000003 local
n_dup="$(python3 -c "import sqlite3;print(sqlite3.connect('$TMP/rot/ledger-index.sqlite3').execute(\"select count(*) from dispatch_rows where ticket='rot-3' and lane='build' and ts_epoch=1700000003\").fetchone()[0])")"
[ "$n_dup" = "1" ] && ok "index-upsert-dedupes-identical-tuple" || not_ok "index-upsert-dedupes-identical-tuple (count=$n_dup)"
# legacy db (no UNIQUE constraint, duplicate rows) migrates on upsert
mkdir -p "$TMP/legacy"
printf '%s\n' "$HDR12" >"$TMP/legacy/dispatch-log.tsv"
python3 - "$TMP/legacy/ledger-index.sqlite3" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE dispatch_rows(ticket TEXT, lane TEXT, ts_epoch INTEGER, source TEXT)")
con.execute("INSERT INTO dispatch_rows VALUES('leg-1','build',1700000001,'local')")
con.execute("INSERT INTO dispatch_rows VALUES('leg-1','build',1700000001,'local')")
con.commit(); con.close()
PYEOF
ledger_index_upsert "$TMP/legacy/dispatch-log.tsv" leg-1 build 1700000001 local
n_leg="$(python3 -c "import sqlite3;print(sqlite3.connect('$TMP/legacy/ledger-index.sqlite3').execute(\"select count(*) from dispatch_rows where ticket='leg-1'\").fetchone()[0])")"
[ "$n_leg" = "1" ] && ok "index-upsert-migrates-legacy-duplicates" || not_ok "index-upsert-migrates-legacy-duplicates (count=$n_leg)"
# rotation prune: rot-1 dropped past .3.gz -> pruned from index; retained keeps hit
expect_rc "index-pruned-dropped-rot-1" 1 ledger_index_has_ticket "$IDXLOG" rot-1
expect_rc "index-retained-rot-8-kept" 0 ledger_index_has_ticket "$IDXLOG" rot-8
cols="$(python3 - "$TMP/rot/ledger-index.sqlite3" <<'PYEOF'
import sqlite3, sys
print(",".join(r[1] for r in sqlite3.connect(sys.argv[1]).execute("PRAGMA table_info(dispatch_rows)")))
PYEOF
)"
[ "$cols" = "ticket,lane,ts_epoch,source" ] && ok "index-schema-columns" || not_ok "index-schema-columns (got $cols)"
# corrupt db: upsert warns but never fails the append evidence path
printf 'not-a-db' >"$TMP/rot/corrupt.sqlite3"
mkdir -p "$TMP/corrupt" && cp "$TMP/rot/corrupt.sqlite3" "$TMP/corrupt/ledger-index.sqlite3" && printf '%s\n' "$HDR12" >"$TMP/corrupt/dispatch-log.tsv"
warn_out="$(ledger_index_upsert "$TMP/corrupt/dispatch-log.tsv" cx build 1 local 2>&1)" || warn_out="UPSET-FAILED"
case "$warn_out" in *"WARN: ticket index update failed"*) ok "index-corrupt-db-warns-not-fails" ;; *) not_ok "index-corrupt-db-warns-not-fails (got: $warn_out)" ;; esac

# --- reader parity on rotated fixture (review row only in .2.gz) ------------
mkdir -p "$TMP/par"
PLOG="$TMP/par/dispatch-log.tsv"
{
  printf '%s\n' "$HDR12"
  printf '1700000100\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tlate-1\tbuild\t\tplatform\t/workspace/x\tLOW\n'
  printf '1700000101\t2026-12-01T00:00:00Z\tdesigner\tbuild\tm\t-\tlatest-1\tbuild\t\tplatform\t/workspace/x\tLOW\n'
} >"$PLOG"
{
  printf '%s\n' "$HDR12"
  printf '1700000090\t2026-12-01T00:00:00Z\ttester\tbuild\tm\t-\tmid-1\tbuild\t\tplatform\t/workspace/x\tLOW\n'
  printf '1700000091\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tlatest-1\tbuild\t\tplatform\t/workspace/x\tLOW\n'
} | gzip >"$PLOG.1.gz"
{
  printf '%s\n' "$HDR12"
  printf '1700000080\t2026-12-01T00:00:00Z\treview\tplan\tm\t-\trevrot\tbuild\t\tplatform\t/workspace/x\tLOW\n'
} | gzip >"$PLOG.2.gz"
ledger_index_upsert "$PLOG" revrot review 1700000080 local
ledger_index_upsert "$PLOG" late-1 build 1700000100 local
# index present
expect_rc "parity-review-via-index" 0 ledger_has_review "$PLOG" revrot
expect_rc "parity-ticket-via-index" 0 ledger_has_ticket "$PLOG" revrot
expect_rc "parity-missing-ticket-with-index" 1 ledger_has_ticket "$PLOG" ghost-1
expect_rc "parity-role-scope-ticket-via-index" 0 log_has_ticket_row "$PLOG" revrot
expect_rc "parity-role-lane-via-fallback-with-index" 0 log_has_role_lane "$PLOG" mid-1 tester
expect_rc "latest-role-designer-after-rotate" 0 log_latest_role_lane_ok "$PLOG" latest-1 designer
expect_rc "latest-role-build-superseded" 1 log_latest_role_lane_ok "$PLOG" latest-1 build
# index deleted: fallback scan must give identical answers
rm -f "$TMP/par/ledger-index.sqlite3"
expect_rc "parity-review-via-fallback-gz" 0 ledger_has_review "$PLOG" revrot
expect_rc "parity-missing-ticket-fallback" 1 ledger_has_ticket "$PLOG" ghost-1
expect_rc "parity-role-lane-fallback" 0 log_has_role_lane "$PLOG" mid-1 tester
expect_rc "parity-role-scope-ticket-fallback" 0 log_has_ticket_row "$PLOG" revrot
ledger_rows "$PLOG" >"$TMP/par/rows.tsv"
[ "$(grep -c '^ts_epoch' "$TMP/par/rows.tsv")" = "1" ] && ok "parity-single-header" || not_ok "parity-single-header"
ord="$(grep -n 'revrot\|mid-1\|late-1' "$TMP/par/rows.tsv" | cut -d: -f1 | tr '\n' ' ')"
case "$ord" in *" "*) set -- $ord; [ "$1" -lt "$2" ] && [ "$2" -lt "$3" ] && ok "parity-generation-order" || not_ok "parity-generation-order ($ord)" ;; *) not_ok "parity-generation-order ($ord)" ;; esac

# --- stuck-detect + audit-lane readers across generations -------------------
mkdir -p "$TMP/scan"
{
  printf '%s\n' "$HDR12"
  printf '1700000200\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tstuck-1\tbuild\t\trepo\t/workspace/x\tLOW\n'
} >"$TMP/scan/dispatch-log.tsv"
{
  printf '%s\n' "$HDR12"
  printf '1700000190\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tstuck-1\tbuild\t\trepo\t/workspace/x\tLOW\n'
  printf '1700000191\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tstuck-1\tbuild\t\trepo\t/workspace/x\tLOW\n'
  printf '1700000192\t2026-12-01T00:00:00Z\tarchitect\tplan\tnvidia/moonshotai/kimi-k3.1-pro\thigh\tarch-x\tbuild\t\tplatform\t/workspace/x\tLOW\n'
} | gzip >"$TMP/scan/dispatch-log.tsv.1.gz"
rc=0; out="$(bash "$HERE/stuck-detect.sh" "$TMP/scan/dispatch-log.tsv")" || rc=$?
[ "$rc" = "1" ] && printf '%s' "$out" | grep -qF "STUCK ticket=stuck-1 lane=build count=3" && ok "stuck-detect-across-generations" || not_ok "stuck-detect-across-generations (rc=$rc out=$out)"
rc=0; out="$(bash "$HERE/audit-lane-dispatch.sh" "$TMP/scan/dispatch-log.tsv" 2>&1)" || rc=$?
[ "$rc" = "1" ] && printf '%s' "$out" | grep -qF "VIOLATION no-reason lane=architect" && ok "audit-lane-across-generations" || not_ok "audit-lane-across-generations (rc=$rc out=$out)"

# --- local writer integration (minimal exec harness, stub opencode) ----------
ROOT="$TMP/lroot"; mkdir -p "$ROOT/scripts" "$ROOT/opencode/models"
for f in opencode-exec.sh main-dir.sh check-brief-secrets.sh check-brief-risk.sh conf-lib.sh dispatch-rules.sh secret-registry.sh owner-confirm.sh scripted-commit.sh env-lib.sh ledger-lib.sh; do
  cp "$HERE/$f" "$ROOT/scripts/$f"
done
chmod +x "$ROOT/scripts/"*.sh
cp "$HERE/../routing.json" "$ROOT/routing.json"
cp "$HERE/../opencode/models/build.json" "$ROOT/opencode/models/build.json"
printf '# WORKSPACE_SLUG=test-workspace\n' >"$ROOT/scripts/workspace.conf"
git init -q --bare "$TMP/lorigin.git"
git init -q "$ROOT"
git -C "$ROOT" config user.email "test@example.com"; git -C "$ROOT" config user.name "test"
git -C "$ROOT" config commit.gpmsg false 2>/dev/null || true
git -C "$ROOT" checkout -qb main 2>/dev/null || git -C "$ROOT" checkout -b main
printf 'x\n' >"$ROOT/file.txt"; git -C "$ROOT" add -A; git -C "$ROOT" commit -qm init
git -C "$ROOT" remote add origin "$TMP/lorigin.git"; git -C "$ROOT" push -q -u origin main
git -C "$TMP/lorigin.git" symbolic-ref HEAD refs/heads/main
git -C "$ROOT" fetch -q origin
export OPENCODE_EXEC_STATE="$TMP/lstate" OPENCODE_EXEC_ROOT="$ROOT"
export OPENCODE_AUTH_FILE="$TMP/auth.json" OPENCODE_BIN="/bin/true"
printf '{}' >"$TMP/auth.json"; mkdir -p "$OPENCODE_EXEC_STATE"
printf '%s\t%s\t%s\n' "seed" "row" "$PAD" >/dev/null
{ printf '%s\n' "$HDR12"; printf '1\t2026-12-01T00:00:00Z\tbuild\tbuild\tm\t-\tseed-1\tbuild\t%s\tplatform\t%s\tLOW\n' "$PAD" "$ROOT"; } >"$OPENCODE_EXEC_STATE/dispatch-log.tsv"
rc=0
out="$(LEDGER_ROTATE_BYTES=200 bash "$ROOT/scripts/opencode-exec.sh" --lane build --ticket ledger-w1 --dir "$ROOT" --task-class build -- "test task" 2>&1)" || rc=$?
[ "$rc" = "0" ] && ok "local-writer-run-ok" || not_ok "local-writer-run-ok (rc=$rc: $out)"
[ -f "$OPENCODE_EXEC_STATE/dispatch-log.tsv.1.gz" ] && ok "local-writer-rotated" || not_ok "local-writer-rotated"
head -n 1 "$OPENCODE_EXEC_STATE/dispatch-log.tsv" | grep -qF "risk" && ok "local-writer-fresh-header-12col" || not_ok "local-writer-fresh-header-12col"
check_contains "local-writer-row-after-rotation" "$OPENCODE_EXEC_STATE/dispatch-log.tsv" "ledger-w1"
if [ "$HAVE_SQLITE3" = "1" ] || [ -d "$TMP/fakebin" ]; then
  [ -f "$OPENCODE_EXEC_STATE/ledger-index.sqlite3" ] && ok "local-writer-index-created" || not_ok "local-writer-index-created"
  expect_rc "local-writer-indexed" 0 ledger_index_has_ticket "$OPENCODE_EXEC_STATE/dispatch-log.tsv" ledger-w1
fi
rows_before="$(wc -l <"$OPENCODE_EXEC_STATE/dispatch-log.tsv" | tr -d ' ')"
rc=0
out="$(LEDGER_ROTATE_BYTES=abc bash "$ROOT/scripts/opencode-exec.sh" --lane build --ticket ledger-w2 --dir "$ROOT" --task-class build -- "test task" 2>&1)" || rc=$?
[ "$rc" = "64" ] && printf '%s' "$out" | grep -qF "LEDGER_ROTATE_BYTES" && ok "local-writer-invalid-threshold-dies-64" || not_ok "local-writer-invalid-threshold-dies-64 (rc=$rc: $out)"
rows_after="$(wc -l <"$OPENCODE_EXEC_STATE/dispatch-log.tsv" | tr -d ' ')"
[ "$rows_before" = "$rows_after" ] && ok "local-writer-invalid-threshold-no-append" || not_ok "local-writer-invalid-threshold-no-append"

# --- remote writer integration (source entry, call log_dispatch) -------------
(
  unset OPENCODE_RUNNER_PASSWORD || true
  export OPENCODE_RUNNER_ENV=/nonexistent
  export OPENCODE_EXEC_STATE="$TMP/rstate"
  # shellcheck disable=SC1091
  source "$HERE/remote-opencode-exec.sh"
  mkdir -p "$TMP/rstate"
  LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" remote-1 build "$PAD"
  LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" remote-2 build "$PAD"
  LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" remote-3 build "$PAD"
) 2>"$TMP/remote.err" || { cat "$TMP/remote.err"; not_ok "remote-writer-runs"; }
[ -f "$TMP/rstate/dispatch-log.tsv.1.gz" ] && ok "remote-writer-rotated" || not_ok "remote-writer-rotated"
hdr_cols="$(head -n 1 "$TMP/rstate/dispatch-log.tsv" | awk -F'\t' '{print NF}')"
[ "$hdr_cols" = "11" ] && ok "remote-writer-fresh-header-11col" || not_ok "remote-writer-fresh-header-11col (cols=$hdr_cols)"
check_contains "remote-writer-row-after-rotation" "$TMP/rstate/dispatch-log.tsv" "remote-3"
if [ -f "$TMP/rstate/ledger-index.sqlite3" ]; then ok "remote-writer-index-created"; else not_ok "remote-writer-index-created"; fi
rsrc="$(python3 -c "import sqlite3;print(sqlite3.connect('$TMP/rstate/ledger-index.sqlite3').execute(\"select source from dispatch_rows where ticket='remote-2'\").fetchone()[0])" 2>/dev/null || echo MISSING)"
[ "$rsrc" = "remote" ] && ok "remote-writer-index-source-remote" || not_ok "remote-writer-index-source-remote (got $rsrc)"

# --- sqlite3-absent degradation ----------------------------------------------
mkdir -p "$TMP/emptybin"
# upsert is a silent no-op without sqlite3 and creates no db
err_out="$(PATH="$TMP/emptybin" ledger_index_upsert "$TMP/par/dispatch-log.tsv" ghost build 1 local 2>&1)"
[ -z "$err_out" ] && ok "absent-sqlite-upsert-silent" || not_ok "absent-sqlite-upsert-silent (got: $err_out)"
# readers still answer via fallback in a PATH without sqlite3 (farm of
# coreutils symlinks when a real sqlite3 exists; plain PATH otherwise)
ABSENT_PATH="$PATH"
if [ "$HAVE_SQLITE3" = "1" ] || [ -d "$TMP/fakebin" ]; then
  mkdir -p "$TMP/nosqlite-bin"
  for d in /usr/bin /bin; do
    for f in "$d"/*; do
      b="$(basename "$f")"
      [ "$b" = "sqlite3" ] && continue
      [ -e "$TMP/nosqlite-bin/$b" ] || ln -s "$f" "$TMP/nosqlite-bin/$b" 2>/dev/null || true
    done
  done
  ABSENT_PATH="$TMP/nosqlite-bin"
fi
if ( PATH="$ABSENT_PATH"; ! command -v sqlite3 >/dev/null 2>&1 ); then
  rc=0; ( PATH="$ABSENT_PATH"; ledger_has_review "$PLOG" revrot ) || rc=$?
  check_rc "absent-sqlite-reader-fallback-review" "$rc" "0"
  (
    unset OPENCODE_RUNNER_PASSWORD || true
    export OPENCODE_RUNNER_ENV=/nonexistent
    export OPENCODE_EXEC_STATE="$TMP/rstate-absent"
    # shellcheck disable=SC1091
    source "$HERE/remote-opencode-exec.sh"
    mkdir -p "$TMP/rstate-absent"
    PATH="$ABSENT_PATH" LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" absent-1 build "$PAD"
    PATH="$ABSENT_PATH" LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" absent-2 build "$PAD"
    PATH="$ABSENT_PATH" LEDGER_ROTATE_BYTES=200 log_dispatch build build "opencode-go/muse-ember-1.1" "" absent-3 build "$PAD"
  ) 2>"$TMP/remote-absent.err" || { cat "$TMP/remote-absent.err"; not_ok "absent-sqlite-remote-writer-runs"; }
  check_contains "absent-sqlite-remote-append-works" "$TMP/rstate-absent/dispatch-log.tsv" "absent-3"
  [ -f "$TMP/rstate-absent/dispatch-log.tsv.1.gz" ] && ok "absent-sqlite-remote-rotation-works" || not_ok "absent-sqlite-remote-rotation-works"
  [ ! -e "$TMP/rstate-absent/ledger-index.sqlite3" ] && ok "absent-sqlite-no-index-db" || not_ok "absent-sqlite-no-index-db"
else
  not_ok "absent-sqlite-simulation-available"
fi

# --- lock-FD inheritance kill tests -------------------------------------------
# Parent holds every lock (repo/remote/slot/local + ledger) and spawns
# a slow external child (gzip during rotation, sqlite3 during
# indexing, sed via the sql-escape substitution, dirname via the db
# path substitution). SIGKILL the parent while the child sleeps: every
# lock must be free immediately, even though the orphaned child (and
# any substitution shell waiting on it) is still alive, because
# neither inherited a lock fd.
mkdir -p "$TMP/killtest"
cat >"$TMP/killtest/parent.sh" <<'EOF'
#!/usr/bin/env bash
# $1 = gzip|sqlite3|sed|dirname, $2 = logfile, $3 = other-locks dir
. "$KILL_LIB"
exec {REPO_LOCK_FD}>"$3/repo.lock"; ( flock "$REPO_LOCK_FD" ) || exit 1
exec {REMOTE_LOCK_FD}>"$3/remote.lock"; ( flock "$REMOTE_LOCK_FD" ) || exit 1
exec {REMOTE_SLOT_FD}>"$3/remote-slot.lock"; ( flock "$REMOTE_SLOT_FD" ) || exit 1
exec {LOCAL_LOCK_FD}>"$3/local.lock"; ( flock "$LOCAL_LOCK_FD" ) || exit 1
ledger_lock_acquire "$2" || exit 1
if [ "$1" = "gzip" ]; then
  _hdr="$( ledger_close_lock_fds; printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk')"
  LEDGER_ROTATE_BYTES=200 ledger_rotate_if_needed "$2" "$_hdr" || exit 1
else
  ledger_index_upsert "$2" killprobe build 1700000999 local || exit 1
fi
ledger_lock_release
EOF
make_slow_stub() { # <bindir> <cmdname> <ready> <pidfile>
  mkdir -p "$1"
  cat >"$1/$2" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$\$" >"$4"
: >"$3"
exec sleep 30
EOF
  chmod +x "$1/$2"
}
kill_probe_all_locks() { # <log> <lockdir>: 0 when every lock is immediately flock-free
  local _f _rc=0
  for _f in "${1%/*}/dispatch-log.lock" "$2"/*.lock; do
    [ -e "$_f" ] || continue
    timeout 3 flock -n "$_f" true >/dev/null 2>&1 || _rc=$?
  done
  return "$_rc"
}
run_kill_test() { # <name> <mode>
  local _name="$1" _mode="$2" _dir _ready _pidf _ppid _tries _orphan _rc=0 _lockdir
  _dir="$TMP/killtest/$_mode"; _lockdir="$_dir/locks"
  mkdir -p "$_dir" "$_lockdir"
  _ready="$_dir/ready"; _pidf="$_dir/pid"
  local _log="$_dir/dispatch-log.tsv"
  printf '%s\n' "$HDR12" >"$_log"
  printf 'x%.0s' $(seq 1 300) >>"$_log"
  if [ "$_mode" = "dirname" ]; then
    # First dirname call (ledger_lock_acquire lockfile) delegates to
    # the real binary so the ledger lock is held; later calls (db
    # path in ledger_index_db_for, via the upsert's substitution)
    # sleep, with every lock held.
    local _real_dirname; _real_dirname="$(command -v dirname)"
    mkdir -p "$_dir/bin"
    cat >"$_dir/bin/dirname" <<EOF
#!/usr/bin/env bash
_c="$_dir/dirname-count"; _n=0
[ -f "\$_c" ] && _n=\$(cat "\$_c")
_n=\$((_n+1)); printf '%s\n' "\$_n" >"\$_c"
if [ "\$_n" -eq 1 ]; then exec "$_real_dirname" "\$@"; fi
printf '%s\n' "\$\$" >"$_pidf"
: >"$_ready"
exec sleep 30
EOF
    chmod +x "$_dir/bin/dirname"
  else
    make_slow_stub "$_dir/bin" "$_mode" "$_ready" "$_pidf"
  fi
  KILL_LIB="$HERE/ledger-lib.sh" PATH="$_dir/bin:$PATH" bash "$TMP/killtest/parent.sh" "$_mode" "$_log" "$_lockdir" >/dev/null 2>&1 &
  _ppid=$!
  _tries=0
  while [ ! -f "$_ready" ] && [ "$_tries" -lt 50 ]; do sleep 0.1; _tries=$((_tries+1)); done
  if [ ! -f "$_ready" ]; then
    kill -9 "$_ppid" 2>/dev/null || true; wait "$_ppid" 2>/dev/null || true
    not_ok "$_name-child-started"
    return 0
  fi
  kill -9 "$_ppid" || true
  wait "$_ppid" 2>/dev/null || true
  _orphan="$(cat "$_pidf" 2>/dev/null || true)"
  if [ -n "$_orphan" ] && kill -0 "$_orphan" 2>/dev/null; then
    ok "$_name-orphan-still-sleeps"
  else
    not_ok "$_name-orphan-still-sleeps"
  fi
  kill_probe_all_locks "$_log" "$_lockdir" || _rc=$?
  check_rc "$_name-all-locks-free-after-sigkill" "$_rc" "0"
  [ -n "$_orphan" ] && kill "$_orphan" 2>/dev/null || true
  return 0
}
run_kill_test "kill-during-slow-gzip" gzip
run_kill_test "kill-during-slow-sqlite3" sqlite3
run_kill_test "kill-during-slow-sed" sed
run_kill_test "kill-during-slow-dirname" dirname

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
