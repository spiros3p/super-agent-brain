#!/usr/bin/env bash
# Offline tests for the E3 consecutive-failure counter in pump-prepare.sh
# (v1 step 4; replaces stuck-detect.sh): trailing consecutive rc!=0 rows
# per (repo,ticket) in dispatch-outcomes.tsv, success resets, manual
# unblock marker starts a fresh counting window. Integration (pump
# blocking behaviour) is covered in queue-pump.test.sh 12c-12j.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/pump-prepare-test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT INT TERM

export STATE="$TMP/state"
mkdir -p "$STATE/queue"
# shellcheck disable=SC1091
. "$HERE/queue-lib.sh"
# shellcheck disable=SC1091
. "$HERE/pump-prepare.sh"

pass=0; fail=0
check() { # <name> <got> <want>
  if [ "$2" = "$3" ]; then echo "ok: $1"; pass=$((pass+1)); else echo "NOT OK: $1 (got [$2] want [$3])"; fail=$((fail+1)); fi
}

OC="$TMP/dispatch-outcomes.tsv"
row() { # <ts> <ticket> <lane> <repo> <rc>
  printf '%s\t2026-11-20T00:00:00Z\t%s\t%s\t%s\t%s\tdeadbeef\n' "$1" "$2" "$3" "$4" "$5"
}
hdr() { printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n'; }

# Missing + header-only files never block.
check "missing-outcomes-zero" "$(consec_failures "$TMP/nope.tsv" svc-a t1 0)" "0"
{ hdr; } >"$OC"
check "header-only-zero" "$(consec_failures "$OC" svc-a t1 0)" "0"

# 4 successes never block.
{ hdr; row 100 t1 build svc-a 0; row 101 t1 build svc-a 0; row 102 t1 build svc-a 0; row 103 t1 build svc-a 0; } >"$OC"
check "four-successes-zero" "$(consec_failures "$OC" svc-a t1 0)" "0"

# 3 consecutive failures count 3; 2 count 2.
{ hdr; row 100 t1 build svc-a 1; row 101 t1 build svc-a 1; row 102 t1 build svc-a 1; } >"$OC"
check "three-fails-count-3" "$(consec_failures "$OC" svc-a t1 0)" "3"
{ hdr; row 100 t1 build svc-a 1; row 101 t1 build svc-a 1; } >"$OC"
check "two-fails-count-2" "$(consec_failures "$OC" svc-a t1 0)" "2"

# Success resets: F,F,S,F,F -> 2 (any lane counts toward the ticket).
{ hdr; row 100 t1 build svc-a 1; row 101 t1 build svc-a 1; row 102 t1 build svc-a 0; row 103 t1 review svc-a 24; row 104 t1 build svc-a 1; } >"$OC"
check "success-resets-then-2" "$(consec_failures "$OC" svc-a t1 0)" "2"
{ hdr; row 100 t1 build svc-a 1; row 101 t1 build svc-a 1; row 102 t1 build svc-a 1; row 103 t1 build svc-a 0; } >"$OC"
check "trailing-success-zero" "$(consec_failures "$OC" svc-a t1 0)" "0"

# Other-ticket rows neither count nor reset; other-repo same-ticket rows ignored.
{ hdr; row 100 t1 build svc-a 1; row 101 t2 build svc-a 1; row 102 t1 build svc-a 1; row 103 t1 build svc-b 1; row 104 t1 build svc-a 1; } >"$OC"
check "other-ticket-no-reset" "$(consec_failures "$OC" svc-a t1 0)" "3"
check "other-repo-scoped" "$(consec_failures "$OC" svc-b t1 0)" "1"

# Marker window: rows at/before marker ts ignored; rows after count.
{ hdr; row 100 t1 build svc-a 1; row 101 t1 build svc-a 1; row 102 t1 build svc-a 1; row 200 t1 build svc-a 1; } >"$OC"
check "marker-excludes-prior" "$(consec_failures "$OC" svc-a t1 150)" "1"
check "marker-at-last-fail-zero" "$(consec_failures "$OC" svc-a t1 200)" "0"
check "marker-zero-counts-all" "$(consec_failures "$OC" svc-a t1 0)" "4"

# unblock_marker_ts parsing: valid, missing, invalid.
printf 'ts_epoch=4242\nts_iso=2026-11-20T00:00:00Z\n' >"$STATE/queue/svc-a__t1.unblocked"
check "marker-ts-valid" "$(unblock_marker_ts svc-a t1)" "4242"
printf 'bogus\n' >"$STATE/queue/svc-a__t1.unblocked"
check "marker-ts-invalid-zero" "$(unblock_marker_ts svc-a t1)" "0"
rm -f "$STATE/queue/svc-a__t1.unblocked"
check "marker-ts-missing-zero" "$(unblock_marker_ts svc-a t1)" "0"

echo "---"
echo "passed: $pass, failed expectations: $fail"
[ "$fail" -eq 0 ]
