#!/usr/bin/env bash
# Offline tests for scripts/quota-meter.sh: stub curl only (no network).
# Verifies auth key travels via curl stdin config (never argv), percent
# strings are coerced, and missing jq fails with the documented error code.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
METER="$HERE/quota-meter.sh"

TMP="$(mktemp -d /tmp/quota-meter-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/bin"
cat >"$TMP/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"${QM_ARGV_LOG:?}"
cat >"${QM_STDIN_LOG:?}"
printf '%s\n%s' "${QM_BODY:?}" "${QM_STATUS:-200}"
EOF
chmod +x "$TMP/bin/curl"

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }

KEY="qm-secret-fixed"
export QM_ARGV_LOG="$TMP/argv.log" QM_STDIN_LOG="$TMP/stdin.log"
export QM_BODY='{"usage":{"rolling":{"percent":12,"resetsAt":"2026-12-23T00:00:00Z","status":"ok"}}}'
export QM_STATUS=200

# 1. Auth key goes through curl stdin config, never argv; below warn -> 0.
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "below-warn-exit" "$rc" "0"
if grep -qF -- "$KEY" "$QM_ARGV_LOG"; then bad "key leaked in curl argv"; else ok "key absent from curl argv"; fi
if grep -qF -- "header = \"Authorization: Bearer $KEY\"" "$QM_STDIN_LOG"; then
  ok "key present in curl stdin config"
else
  bad "key missing from curl stdin config: $(cat "$QM_STDIN_LOG")"
fi
if grep -qx -- "-K" "$QM_ARGV_LOG" && grep -qx -- "-" "$QM_ARGV_LOG"; then
  ok "curl reads config from stdin"
else
  bad "curl -K - missing from argv"
fi
# v1 step 5 (F06): curl bounded by --connect-timeout 5 / --max-time 20,
# as adjacent argv pairs on the command line (stdin config flow kept).
if awk 'prev=="--connect-timeout" && $0=="5" { f=1 } { prev=$0 } END { exit !f }' "$QM_ARGV_LOG"; then
  ok "curl-connect-timeout-5"
else
  bad "curl-connect-timeout-5: $(paste -sd' ' "$QM_ARGV_LOG")"
fi
if awk 'prev=="--max-time" && $0=="20" { f=1 } { prev=$0 } END { exit !f }' "$QM_ARGV_LOG"; then
  ok "curl-max-time-20"
else
  bad "curl-max-time-20: $(paste -sd' ' "$QM_ARGV_LOG")"
fi

# 2. String percent ("85") is coerced; at/above warn -> 2.
export QM_BODY='{"usage":{"rolling":{"percent":"85","resetsAt":"x","status":"ok"}}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" >/dev/null 2>&1 || rc=$?
eq "string-percent-warn-exit" "$rc" "2"

# 3. String percent at/above crit -> 3.
export QM_BODY='{"usage":{"weekly":{"percent":"97","resetsAt":"x","status":"limit"}}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" >/dev/null 2>&1 || rc=$?
eq "string-percent-crit-exit" "$rc" "3"

# 4. Quote/backslash key stays one escaped quoted config value.
ESCAPED_KEY='ab"cd\ef'
export QM_BODY='{"usage":{"rolling":{"percent":1,"resetsAt":"x","status":"ok"}}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$ESCAPED_KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" >/dev/null 2>&1 || rc=$?
eq "escaped-key-exit" "$rc" "0"
if grep -qF -- 'header = "Authorization: Bearer ab\"cd\\ef"' "$QM_STDIN_LOG"; then
  ok "escaped-key-config"
else
  bad "escaped-key-config: $(cat "$QM_STDIN_LOG")"
fi

# 5. Missing jq -> exit 4, no curl call requirement.
BASH_BIN="$(command -v bash)"
mkdir -p "$TMP/nojq"
rc=0
PATH="$TMP/nojq" OPENCODE_GO_API_KEY="$KEY" "$BASH_BIN" "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  >"$TMP/nojq.out" 2>"$TMP/nojq.err" || rc=$?
eq "missing-jq-exit" "$rc" "4"
if grep -qF -- "missing jq" "$TMP/nojq.err"; then
  ok "missing-jq-msg"
else
  bad "missing-jq-msg: $(cat "$TMP/nojq.err")"
fi

# 6. Non-200 endpoint -> exit 4.
export QM_STATUS=500 QM_BODY='{"error":"boom"}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" >/dev/null 2>&1 || rc=$?
eq "http-error-exit" "$rc" "4"

# 7. --snapshot: header, 3 windows, floors string percents, single ts,
#    prior content replaced wholesale, no tmp leftovers, threshold exit kept.
export QM_STATUS=200
export QM_BODY='{"usage":{"rolling":{"percent":"12.9","resetsAt":"2026-12-23T00:00:00Z","status":"ok"},"weekly":{"percent":"85.6","resetsAt":"2026-12-29T00:00:00Z","status":"limit"},"monthly":{"percent":42,"resetsAt":"2027-01-01T00:00:00Z","status":"ok"}}}'
mkdir -p "$TMP/snapdir"
printf 'PRIOR-CONTENT\n' >"$TMP/snapdir/snapshot.tsv"
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot "$TMP/snapdir/snapshot.tsv" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-warn-exit" "$rc" "2"
eq "snapshot-line1" "$(sed -n '1p' "$TMP/snapdir/snapshot.tsv")" "$(printf '# quota-snapshot\t1')"
eq "snapshot-header" "$(sed -n '2p' "$TMP/snapdir/snapshot.tsv")" \
  "$(printf 'ts_epoch\tts_iso\twindow\tpercent\tresets_at\tstatus')"
eq "snapshot-line-count" "$(wc -l <"$TMP/snapdir/snapshot.tsv" | tr -d ' ')" "5"
if grep -qF -- "PRIOR-CONTENT" "$TMP/snapdir/snapshot.tsv"; then
  bad "snapshot-prior-replaced"
else
  ok "snapshot-prior-replaced"
fi
eq "snapshot-no-tmp-leftovers" "$(ls -A "$TMP/snapdir")" "snapshot.tsv"
ROW1="$(awk -F '\t' 'NR==3{print $3"\t"$4"\t"$5"\t"$6}' "$TMP/snapdir/snapshot.tsv")"
ROW2="$(awk -F '\t' 'NR==4{print $3"\t"$4"\t"$5"\t"$6}' "$TMP/snapdir/snapshot.tsv")"
ROW3="$(awk -F '\t' 'NR==5{print $3"\t"$4"\t"$5"\t"$6}' "$TMP/snapdir/snapshot.tsv")"
eq "snapshot-row-rolling" "$ROW1" "$(printf 'rolling\t12\t2026-12-23T00:00:00Z\tok')"
eq "snapshot-row-weekly" "$ROW2" "$(printf 'weekly\t85\t2026-12-29T00:00:00Z\tlimit')"
eq "snapshot-row-monthly" "$ROW3" "$(printf 'monthly\t42\t2027-01-01T00:00:00Z\tok')"
TS_EPOCHS="$(awk -F '\t' 'NR>2{print $1}' "$TMP/snapdir/snapshot.tsv" | sort -u)"
TS_ISOS="$(awk -F '\t' 'NR>2{print $2}' "$TMP/snapdir/snapshot.tsv" | sort -u)"
eq "snapshot-ts-epoch-single" "$(printf '%s\n' "$TS_EPOCHS" | wc -l | tr -d ' ')" "1"
eq "snapshot-ts-iso-single" "$(printf '%s\n' "$TS_ISOS" | wc -l | tr -d ' ')" "1"
case "$TS_EPOCHS" in
  *[!0-9]*|'') bad "snapshot-ts-epoch-numeric ($TS_EPOCHS)" ;;
  *) ok "snapshot-ts-epoch-numeric" ;;
esac
ISO_EPOCH="$(date -u -d "$TS_ISOS" +%s 2>/dev/null || printf 'bad')"
eq "snapshot-ts-epoch-iso-consistent" "$ISO_EPOCH" "$TS_EPOCHS"
if grep -qF -- "$KEY" "$TMP/snapdir/snapshot.tsv"; then
  bad "snapshot-no-secret"
else
  ok "snapshot-no-secret"
fi

# 8. Meter failure (non-200, then no .usage) writes nothing: prior
#    snapshot stays byte-identical, no tmp leftovers.
cp "$TMP/snapdir/snapshot.tsv" "$TMP/snapdir/expected.tsv"
export QM_STATUS=500 QM_BODY='{"error":"boom"}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot "$TMP/snapdir/snapshot.tsv" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-httpfail-exit" "$rc" "4"
if cmp -s "$TMP/snapdir/snapshot.tsv" "$TMP/snapdir/expected.tsv"; then
  ok "snapshot-httpfail-preserves-prior"
else
  bad "snapshot-httpfail-preserves-prior"
fi
export QM_STATUS=200 QM_BODY='{"nope":{}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot "$TMP/snapdir/snapshot.tsv" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-nousage-exit" "$rc" "4"
if cmp -s "$TMP/snapdir/snapshot.tsv" "$TMP/snapdir/expected.tsv"; then
  ok "snapshot-nousage-preserves-prior"
else
  bad "snapshot-nousage-preserves-prior"
fi
rm -f "$TMP/snapdir/expected.tsv"
eq "snapshot-fail-no-tmp-leftovers" "$(ls -A "$TMP/snapdir")" "snapshot.tsv"

# 9. Snapshot to missing dir -> exit 4 (even below warn), no file created.
export QM_STATUS=200
export QM_BODY='{"usage":{"rolling":{"percent":1,"resetsAt":"x","status":"ok"}}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot "$TMP/missing-dir/snapshot.tsv" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-missing-dir-exit" "$rc" "4"
if [ -e "$TMP/missing-dir/snapshot.tsv" ] || [ -e "$TMP/missing-dir" ]; then
  bad "snapshot-missing-dir-no-file"
else
  ok "snapshot-missing-dir-no-file"
fi
if grep -qF -- "cannot write snapshot" "$TMP/err"; then
  ok "snapshot-missing-dir-msg"
else
  bad "snapshot-missing-dir-msg: $(cat "$TMP/err")"
fi

# 10. --snapshot without arg (or empty) -> usage exit 64.
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-noarg-exit" "$rc" "64"
if grep -qF -- "--snapshot needs a path" "$TMP/err"; then
  ok "snapshot-noarg-msg"
else
  bad "snapshot-noarg-msg: $(cat "$TMP/err")"
fi
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot '' >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-emptyarg-exit" "$rc" "64"

# 11. Combo --json --snapshot: both outputs work, exit threshold-driven.
export QM_BODY='{"usage":{"rolling":{"percent":1,"resetsAt":"x","status":"ok"}}}'
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --json --snapshot "$TMP/snapdir/combo.tsv" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-json-combo-exit" "$rc" "0"
if jq -e '.usage.rolling.percent == 1' "$TMP/out" >/dev/null 2>&1; then
  ok "snapshot-json-combo-json-out"
else
  bad "snapshot-json-combo-json-out: $(cat "$TMP/out")"
fi
eq "snapshot-json-combo-lines" "$(wc -l <"$TMP/snapdir/combo.tsv" | tr -d ' ')" "3"
eq "snapshot-json-combo-row" \
  "$(awk -F '\t' 'NR==3{print $3"\t"$4"\t"$5"\t"$6}' "$TMP/snapdir/combo.tsv")" \
  "$(printf 'rolling\t1\tx\tok')"

# 12. --snapshot target is an existing directory -> exit 4, dir untouched.
mkdir -p "$TMP/snap-target-dir"
rc=0
PATH="$TMP/bin:$PATH" OPENCODE_GO_API_KEY="$KEY" bash "$METER" \
  --auth-file "$TMP/none.json" --url "http://stub.invalid/usage" \
  --snapshot "$TMP/snap-target-dir" >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "snapshot-dir-target-exit" "$rc" "4"
if grep -qF -- "cannot write snapshot" "$TMP/err"; then
  ok "snapshot-dir-target-msg"
else
  bad "snapshot-dir-target-msg: $(cat "$TMP/err")"
fi
if [ -d "$TMP/snap-target-dir" ] && [ -z "$(ls -A "$TMP/snap-target-dir")" ]; then
  ok "snapshot-dir-target-untouched"
else
  bad "snapshot-dir-target-untouched"
fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
