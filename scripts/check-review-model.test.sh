#!/usr/bin/env bash
# Offline tests for scripts/check-review-model.sh: fixture sqlite DBs
# built via python3 stdlib only, no network. Covers ok/mismatch/unknown
# verdicts, window slicing (id + time), latest-in-window wins, missing/
# corrupt DB degradation, sidecar append + lookup latest-wins.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKER="$HERE/check-review-model.sh"

TMP="$(mktemp -d /tmp/check-review-model-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3 in $2)"; fi; }

# Fixed window: [1700000000, 1700003600] epoch seconds.
WIN_START=1700000000; WIN_END=1700003600
IN_MS=1700001000000; BEFORE_MS=1699990000000; AFTER_MS=1700010000000
CONF="opencode-go/glm-5.3-flash"
SID="ses_fixture_review"

# Fixtures mirror the REAL opencode schema (verified live 2026-12-29):
# session_message(id TEXT PK, session_id, type, seq INTEGER,
# time_created INTEGER ms, time_updated INTEGER, data JSON with
# data.time.created + data.model{providerID,id}). A legacy
# INTEGER-id fixture is kept at the end to prove the fallback anchor.
mk_db() { # <path>: create real-schema session_message
  python3 - "$1" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE IF NOT EXISTS session_message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, type TEXT NOT NULL, seq INTEGER NOT NULL, time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL)")
con.commit(); con.close()
PY
}
add_row() { # <db> <seq> <session> <model-id> <provider> <time-ms>
  python3 - "$1" "$2" "$3" "$4" "$5" "$6" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
seq = int(sys.argv[2]); tms = int(sys.argv[6])
data = {"time": {"created": tms}, "agent": "plan",
        "model": {"id": sys.argv[4], "providerID": sys.argv[5], "variant": "high"}}
con.execute("INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_%04d" % seq, sys.argv[3], "message", seq, tms, tms, json.dumps(data)))
con.commit(); con.close()
PY
}
add_nomodel_row() { # <db> <seq> <session> <time-ms>: outcome-style row, no model
  python3 - "$1" "$2" "$3" "$4" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
seq = int(sys.argv[2]); tms = int(sys.argv[4])
data = {"time": {"created": tms}, "outcome": "succeeded"}
con.execute("INSERT INTO session_message VALUES (?,?,?,?,?,?,?)",
            ("msg_%04d" % seq, sys.argv[3], "message", seq, tms, tms, json.dumps(data)))
con.commit(); con.close()
PY
}
record() { # <db> <premax> <sidecar> <ticket>: sets rc
  rc=0
  bash "$CHECKER" --record "$1" "$SID" "$2" "$WIN_START" "$WIN_END" "$CONF" "$4" "svc-a" "headsha1" "$3" >"$TMP/out" 2>"$TMP/err" || rc=$?
}
field() { # <file> <row-col-awk-expr...> — thin awk helpers below
  awk -F'\t' -v t="$3" '$2==t {print $'"$2"'}' "$1"
}
verdict_of() { field "$1" 7 "$2"; }
asrun_of() { field "$1" 6 "$2"; }

rc=0

# ok: in-window row names the configured model.
DB="$TMP/ok.db"; mk_db "$DB"; add_row "$DB" 1 "$SID" "glm-5.3-flash" "opencode-go" "$IN_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-ok
eq "ok-record-rc0" "$rc" "0"
eq "ok-verdict" "$(verdict_of "$TMP/review-model-checks.tsv" t-ok)" "ok"
eq "ok-asrun" "$(asrun_of "$TMP/review-model-checks.tsv" t-ok)" "opencode-go/glm-5.3-flash"
eq "premax-is-max-id" "$(bash "$CHECKER" --pre-max "$DB" "$SID")" "1"

# mismatch: in-window row names a different model.
DB="$TMP/mismatch.db"; mk_db "$DB"; add_row "$DB" 1 "$SID" "muse-spark" "opencode-go" "$IN_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-mismatch
eq "mismatch-verdict" "$(verdict_of "$TMP/review-model-checks.tsv" t-mismatch)" "mismatch"
eq "mismatch-asrun" "$(asrun_of "$TMP/review-model-checks.tsv" t-mismatch)" "opencode-go/muse-spark"

# unknown: DB exists but no rows for the session.
DB="$TMP/empty.db"; mk_db "$DB"; add_row "$DB" 1 "ses_other" "glm-5.3-flash" "opencode-go" "$IN_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-norows
eq "no-rows-verdict-unknown" "$(verdict_of "$TMP/review-model-checks.tsv" t-norows)" "unknown"
eq "no-rows-asrun-empty" "$(asrun_of "$TMP/review-model-checks.tsv" t-norows)" ""

# unknown: rows exist but all outside the window.
DB="$TMP/outside.db"; mk_db "$DB"
add_row "$DB" 1 "$SID" "glm-5.3-flash" "opencode-go" "$BEFORE_MS"
add_row "$DB" 2 "$SID" "glm-5.3-flash" "opencode-go" "$AFTER_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-outside
eq "outside-window-unknown" "$(verdict_of "$TMP/review-model-checks.tsv" t-outside)" "unknown"

# unknown via id slicing: in-window-time row but id <= pre-max (an
# earlier ticket's row in the persistent session) must not count.
DB="$TMP/premax.db"; mk_db "$DB"
add_row "$DB" 5 "$SID" "glm-5.3-flash" "opencode-go" "$IN_MS"
record "$DB" 5 "$TMP/review-model-checks.tsv" t-premaxed
eq "premax-sliced-unknown" "$(verdict_of "$TMP/review-model-checks.tsv" t-premaxed)" "unknown"
record "$DB" 4 "$TMP/review-model-checks.tsv" t-premaxed-in
eq "premax-passed-inwindow-ok" "$(verdict_of "$TMP/review-model-checks.tsv" t-premaxed-in)" "ok"

# unknown: missing DB file (record still appends, rc 0).
record "$TMP/no-such.db" 0 "$TMP/review-model-checks.tsv" t-missingdb
eq "missing-db-record-rc0" "$rc" "0"
eq "missing-db-unknown" "$(verdict_of "$TMP/review-model-checks.tsv" t-missingdb)" "unknown"

# unknown, never crash: corrupt DB file.
printf 'this is not sqlite at all\n' >"$TMP/corrupt.db"
record "$TMP/corrupt.db" 0 "$TMP/review-model-checks.tsv" t-corrupt
eq "corrupt-db-record-rc0" "$rc" "0"
eq "corrupt-db-unknown" "$(verdict_of "$TMP/review-model-checks.tsv" t-corrupt)" "unknown"
eq "premax-corrupt-prints-0" "$(bash "$CHECKER" --pre-max "$TMP/corrupt.db" "$SID")" "0"

# Latest in-window row wins when two models appear in the window.
DB="$TMP/latest.db"; mk_db "$DB"
add_row "$DB" 1 "$SID" "glm-5.3-flash" "opencode-go" "$IN_MS"
add_row "$DB" 2 "$SID" "deepseek-v4" "opencode-go" "$IN_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-latest
eq "latest-inwindow-wins-mismatch" "$(verdict_of "$TMP/review-model-checks.tsv" t-latest)" "mismatch"
eq "latest-inwindow-asrun" "$(asrun_of "$TMP/review-model-checks.tsv" t-latest)" "opencode-go/deepseek-v4"

# Lookup mode: latest sidecar row for ticket+head wins; missing -> unknown rc0.
eq "lookup-ok" "$(bash "$CHECKER" "$TMP" t-ok headsha1)" "ok opencode-go/glm-5.3-flash"
eq "lookup-flag-form" "$(bash "$CHECKER" --lookup "$TMP" t-mismatch headsha1)" "mismatch opencode-go/muse-spark"
eq "lookup-nosidecar-row" "$(bash "$CHECKER" "$TMP" t-absent headsha1)" "unknown"
eq "lookup-wrong-head" "$(bash "$CHECKER" "$TMP" t-ok otherhead)" "unknown"
rc=0; bash "$CHECKER" "$TMP" t-absent headsha1 >/dev/null 2>&1 || rc=$?
eq "lookup-missing-exit-0" "$rc" "0"
# A later record for the same ticket+head supersedes in lookup.
record "$TMP/mismatch.db" 0 "$TMP/review-model-checks.tsv" t-ok
eq "lookup-latest-supersedes" "$(bash "$CHECKER" "$TMP" t-ok headsha1)" "mismatch opencode-go/muse-spark"

# Header written once, 7 columns.
_hdr="$(head -n 1 "$TMP/review-model-checks.tsv")"
eq "sidecar-header" "$_hdr" "$(printf 'ts_epoch\tticket\trepo\thead_sha\tconfigured\tas_run\tverdict')"
_ncols="$(awk -F'\t' 'NR==2{print NF}' "$TMP/review-model-checks.tsv")"
eq "sidecar-row-cols-7" "$_ncols" "7"

# Real-schema interleave: latest seq row carries no model (outcome
# record) — checker must fall through to the latest model-bearing row.
DB="$TMP/interleave.db"; mk_db "$DB"
add_row "$DB" 1 "$SID" "glm-5.3-flash" "opencode-go" "$IN_MS"
add_nomodel_row "$DB" 2 "$SID" "$IN_MS"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-interleave
eq "interleave-nomodel-latest-still-ok" "$(verdict_of "$TMP/review-model-checks.tsv" t-interleave)" "ok"
eq "premax-real-schema-seq" "$(bash "$CHECKER" --pre-max "$DB" "$SID")" "2"

# Legacy INTEGER-id schema fallback (pre-seq databases): anchor falls
# back to integer id, time from data.time.
DB="$TMP/legacy.db"
python3 - "$DB" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE session_message (id INTEGER PRIMARY KEY, session_id TEXT, data TEXT)")
data = {"model": {"id": "glm-5.3-flash", "providerID": "opencode-go"}, "time": 1700001000000}
con.execute("INSERT INTO session_message VALUES (7,?,?)", ("ses_fixture_review", json.dumps(data)))
con.commit(); con.close()
PY
eq "legacy-premax-int-id" "$(bash "$CHECKER" --pre-max "$DB" "$SID")" "7"
record "$DB" 0 "$TMP/review-model-checks.tsv" t-legacy
eq "legacy-int-id-ok" "$(verdict_of "$TMP/review-model-checks.tsv" t-legacy)" "ok"
eq "legacy-int-id-asrun" "$(asrun_of "$TMP/review-model-checks.tsv" t-legacy)" "opencode-go/glm-5.3-flash"

# Usage errors exit 2.
rc=0; bash "$CHECKER" --record onlyone >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "record-bad-arity-exit-2" "$rc" "2"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
