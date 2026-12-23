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

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
