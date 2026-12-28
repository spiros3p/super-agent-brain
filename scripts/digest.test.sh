#!/usr/bin/env bash
# Offline tests for scripts/digest.sh: DSH_BIN stub only (no dsh, no network).
# Covers dry-run prompt assembly (daily/weekly), stub session+final run,
# session resume argv, stub failure, incomplete final, unknown arg, missing dsh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIGEST="$HERE/digest.sh"

TMP="$(mktemp -d /tmp/digest-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/bin"
cat >"$TMP/bin/dsh-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"${DIGEST_STUB_LOG:?}"
case "${DIGEST_STUB_MODE:-ok}" in
  ok) printf '%s\n' '{"type":"session","sessionId":"sess-test-1"}' '{"type":"final","reason":{"kind":"completed"},"text":"stub digest body"}' ;;
  secret) printf '%s\n' '{"type":"session","sessionId":"sess-secret"}' '{"type":"final","reason":{"kind":"completed"},"text":"body digest-secret-12345 end"}' ;;
  incomplete) printf '%s\n' '{"type":"final","reason":{"kind":"aborted"},"text":"partial"}' ;;
  rawsecret) printf '%s\n' '{"type":"session","sessionId":"sess-raw"}' '{"type":"final","reason":{"kind":"aborted"},"text":"raw ab\"cd\\efgh-1234 end"}' ;;
  fail) echo "stub dsh boom" >&2; exit 3 ;;
esac
EOF
chmod +x "$TMP/bin/dsh-stub"

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }
has() { if grep -qF -- "$3" "$2"; then ok "$1"; else bad "$1 (missing: $3)"; fi; }
lacks() { if grep -qF -- "$3" "$2"; then bad "$1 (unexpected: $3)"; else ok "$1"; fi; }

export XDG_STATE_HOME="$TMP/state"
export OPENCODE_GO_API_KEY="digest-test-key"
export DIGEST_STUB_LOG="$TMP/stub-argv.log"
STATE_DIR="$TMP/state/super-agent-brain"

run_digest() { # <mode-var> <args...> : sets rc/out
  local stub_mode="${1:-ok}"; shift
  rc=0
  DIGEST_STUB_MODE="$stub_mode" DSH_BIN="$TMP/bin/dsh-stub" bash "$DIGEST" "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
}

# 1. Dry-run daily: prompt assembled, no stub call, exit 0.
: >"$DIGEST_STUB_LOG"
run_digest ok daily --dry-run
eq "dry-daily-exit" "$rc" "0"
has "dry-daily-mode" "$TMP/out" "mode: daily"
has "dry-daily-model" "$TMP/out" "(dsh/models/digest.yml)"
has "dry-daily-prompt" "$TMP/out" "Daily additions:"
has "dry-daily-action" "$TMP/out" "State what ran, what parked"
lacks "dry-daily-no-weekly" "$TMP/out" "Weekly additions:"
eq "dry-daily-no-stub-call" "$(wc -c <"$DIGEST_STUB_LOG" | tr -d ' ')" "0"

# 2. Dry-run weekly: weekly additions present, daily absent.
run_digest ok weekly --dry-run
eq "dry-weekly-exit" "$rc" "0"
has "dry-weekly-prompt" "$TMP/out" "Weekly additions:"
has "dry-weekly-rollup" "$TMP/out" "Roll up the week"
lacks "dry-weekly-no-daily" "$TMP/out" "Daily additions:"

# 3. Stub run: session+final JSONL -> digest file written, session saved.
: >"$DIGEST_STUB_LOG"
run_digest ok daily
eq "stub-run-exit" "$rc" "0"
has "stub-run-argv-patch" "$DIGEST_STUB_LOG" "--patch"
has "stub-run-argv-profile" "$DIGEST_STUB_LOG" "headless"
eq "stub-session-saved" "$(cat "$STATE_DIR/digest-session")" "sess-test-1"
out_md="$(ls "$STATE_DIR"/digests/*-daily.md 2>/dev/null | head -n1)"
if [ -n "$out_md" ] && grep -qF "stub digest body" "$out_md"; then
  ok "stub-output-file"
else
  bad "stub-output-file (ls: $(ls "$STATE_DIR"/digests 2>/dev/null))"
fi
has "stub-run-stdout" "$TMP/out" "stub digest body"

# 4. Session resume: pre-seeded session file -> --session-id passed, file kept.
printf '%s\n' "sess-old" >"$STATE_DIR/digest-session"
: >"$DIGEST_STUB_LOG"
run_digest ok daily
eq "resume-exit" "$rc" "0"
has "resume-argv-session" "$DIGEST_STUB_LOG" "--session-id"
has "resume-argv-old" "$DIGEST_STUB_LOG" "sess-old"
eq "resume-session-kept" "$(cat "$STATE_DIR/digest-session")" "sess-old"
rm -f "$STATE_DIR/digest-session"

# 5. Stub failure -> exit 1.
run_digest fail daily
eq "stub-fail-exit" "$rc" "1"
has "stub-fail-msg" "$TMP/err" "dsh failed"

# 6. Incomplete final -> raw saved, exit 1.
run_digest incomplete daily
eq "incomplete-exit" "$rc" "1"
has "incomplete-msg" "$TMP/err" "no completed final text"

# 7. Unknown arg -> exit 64.
rc=0
DSH_BIN="$TMP/bin/dsh-stub" bash "$DIGEST" bogus >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "unknown-arg-exit" "$rc" "64"

# 8. Nonexistent dsh binary (real run) -> run failure exit 1.
rc=0
DSH_BIN="/nonexistent/dsh-xyz" bash "$DIGEST" daily >"$TMP/out" 2>"$TMP/err" || rc=$?
eq "missing-dsh-exit" "$rc" "1"
has "missing-dsh-msg" "$TMP/err" "dsh failed"

# 9. Registered secret in stub final text -> OUT/stdout carry [REDACTED] only.
mkdir -p "$TMP/exec-secret"
printf '%s\n' 'digest-secret-12345' | OPENCODE_EXEC_STATE="$TMP/exec-secret" bash "$HERE/secret-registry.sh" add --ticket digest-ticket >/dev/null 2>&1
export OPENCODE_EXEC_STATE="$TMP/exec-secret"
run_digest secret daily
unset OPENCODE_EXEC_STATE
eq "secret-redact-exit" "$rc" "0"
has "secret-redact-out" "$TMP/out" "[REDACTED]"
lacks "secret-redact-stdout-clean" "$TMP/out" "digest-secret-12345"
out_md_secret="$(ls "$STATE_DIR"/digests/*-daily.md 2>/dev/null | head -n1)"
if [ -n "$out_md_secret" ] && grep -qF "[REDACTED]" "$out_md_secret" && ! grep -qF "digest-secret-12345" "$out_md_secret"; then
  ok "secret-redact-file"
else
  bad "secret-redact-file"
fi

# 10. Incomplete final with JSON-escaped secret in raw JSONL -> RAW copy
# carries [REDACTED], neither escaped nor literal form (IDEA-047 review).
printf '%s\n' 'ab"cd\efgh-1234' | OPENCODE_EXEC_STATE="$TMP/exec-secret" bash "$HERE/secret-registry.sh" add --ticket digest-raw >/dev/null 2>&1
export OPENCODE_EXEC_STATE="$TMP/exec-secret"
run_digest rawsecret daily
unset OPENCODE_EXEC_STATE
eq "rawsecret-exit" "$rc" "1"
has "rawsecret-msg" "$TMP/err" "no completed final text"
raw_file="$(ls "$STATE_DIR"/digests/*-daily.raw.jsonl 2>/dev/null | head -n1)"
if [ -n "$raw_file" ] && grep -qF "[REDACTED]" "$raw_file" \
    && ! grep -qF 'ab\"cd\\efgh-1234' "$raw_file" \
    && ! grep -qF 'ab"cd\efgh-1234' "$raw_file"; then
  ok "rawsecret-redacted"
else
  bad "rawsecret-redacted"
fi

# 11. Redactor failure is fail-closed (audit-p0 A1): selective PATH shim
# fails awk only for the registry scan (secrets.tsv), so the real redactor
# exits nonzero. No new OUT, prior OUT preserved, loud FAIL, exit nonzero.
mkdir -p "$TMP/redact-shim"
_real_awk="$(command -v awk)"
{
  printf '#!/bin/sh\n'
  printf 'case " $* " in *secrets.tsv*) echo shim-awk-boom >&2; exit 1;; esac\n'
  printf 'exec "%s" "$@"\n' "$_real_awk"
} >"$TMP/redact-shim/awk"
chmod +x "$TMP/redact-shim/awk"
printf 'prior-digest-sentinel\n' >"$out_md_secret"
_saved_path="$PATH"
export OPENCODE_EXEC_STATE="$TMP/exec-secret"
export PATH="$TMP/redact-shim:$PATH"
run_digest secret daily
export PATH="$_saved_path"
unset OPENCODE_EXEC_STATE
if [ "$rc" -ne 0 ]; then ok "redact-fail-exit-nonzero"; else bad "redact-fail-exit-nonzero (rc=$rc)"; fi
has "redact-fail-loud" "$TMP/err" "secret redaction failed for final text"
eq "redact-fail-prior-out-preserved" "$(cat "$out_md_secret")" "prior-digest-sentinel"
lacks "redact-fail-no-stdout-body" "$TMP/out" "digest-secret-12345"

# 11b. Redactor failure with no prior OUT: no new OUT file created.
rm -f "$out_md_secret"
export OPENCODE_EXEC_STATE="$TMP/exec-secret"
export PATH="$TMP/redact-shim:$PATH"
run_digest secret daily
export PATH="$_saved_path"
unset OPENCODE_EXEC_STATE
if [ "$rc" -ne 0 ] && [ -z "$(ls "$STATE_DIR"/digests/*-daily.md 2>/dev/null)" ]; then
  ok "redact-fail-no-new-out"
else
  bad "redact-fail-no-new-out (rc=$rc, a daily .md file exists)"
fi

# 12. Redactor failure on the raw-copy path ONLY (audit-p0 A1 review):
# count-based awk shim — secret-registry scans secrets.tsv exactly once
# per redact call, so call 1 (final text) succeeds and call 2 (raw copy)
# fails. This reaches the raw path the test-11 shim (fails every scan)
# never reached. Expect: exit nonzero loud for the raw copy, no new RAW
# (prior RAW preserved byte-identical), and no OUT written (the raw
# branch exits before OUT composition, per current semantics).
mkdir -p "$TMP/redact-shim-count"
rm -f "$TMP/redact-count2"
{
  printf '#!/bin/sh\n'
  printf '_cfile="%s"\n' "$TMP/redact-count2"
  printf 'case " $* " in *secrets.tsv*) _c=0; if [ -f "$_cfile" ]; then _c=$(cat "$_cfile"); fi; _c=$((_c+1)); printf "%%s" "$_c" >"$_cfile"; if [ "$_c" -ge 2 ]; then echo shim-awk-count-boom >&2; exit 1; fi;; esac\n'
  printf 'exec "%s" "$@"\n' "$_real_awk"
} >"$TMP/redact-shim-count/awk"
chmod +x "$TMP/redact-shim-count/awk"
cp "$raw_file" "$TMP/prior-raw.jsonl"
rm -f "$STATE_DIR"/digests/*-daily.md
export OPENCODE_EXEC_STATE="$TMP/exec-secret"
export PATH="$TMP/redact-shim-count:$PATH"
run_digest rawsecret daily
export PATH="$_saved_path"
unset OPENCODE_EXEC_STATE
if [ "$rc" -ne 0 ]; then ok "raw-redact-fail-exit-nonzero"; else bad "raw-redact-fail-exit-nonzero (rc=$rc)"; fi
has "raw-redact-fail-loud" "$TMP/err" "secret redaction failed for raw copy"
lacks "raw-redact-fail-not-final-text" "$TMP/err" "secret redaction failed for final text"
eq "raw-redact-fail-reached-call-2" "$(cat "$TMP/redact-count2" 2>/dev/null || true)" "2"
if cmp -s "$TMP/prior-raw.jsonl" "$raw_file"; then ok "raw-redact-fail-prior-raw-preserved-byte-identical"; else bad "raw-redact-fail-prior-raw-preserved-byte-identical"; fi
if [ -z "$(ls "$STATE_DIR"/digests/*-daily.md 2>/dev/null)" ]; then ok "raw-redact-fail-no-new-out"; else bad "raw-redact-fail-no-new-out (a daily .md file exists)"; fi

# 13. Prompt instructs queue depth + oldest-ticket age facts (IDEA-008).
run_digest ok daily --dry-run
eq "queue-facts-exit" "$rc" "0"
has "queue-facts-file" "$TMP/out" "repo-queue.tsv"
has "queue-facts-depth" "$TMP/out" "queue depth"
has "queue-facts-age" "$TMP/out" "oldest-ticket age"

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
