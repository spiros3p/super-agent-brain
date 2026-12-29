#!/usr/bin/env bash
# Tests for scripts/check-brief-secrets.sh. No network.
# Run: bash scripts/check-brief-secrets.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/check-brief-secrets.sh"

TMP="$(mktemp -d /tmp/check-brief-secrets-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
expect_clean() { # <name> <input-text>
  local name="$1" input="$2"
  if printf '%s' "$input" | bash "$CHECK" >/dev/null 2>"$TMP/$name.err"; then
    echo "ok: $name (clean as expected)"; PASS=$((PASS+1))
  else
    echo "NOT OK: $name should be CLEAN but hit:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
expect_hit() { # <name> [pattern] <input-text...>
  local name="$1" pat="$2"; shift 2
  local input="$*"
  if printf '%s' "$input" | bash "$CHECK" >/dev/null 2>"$TMP/$name.err"; then
    echo "NOT OK: $name should HIT but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    if [ -n "$pat" ] && ! grep -qF -- "$pat" "$TMP/$name.err"; then
      echo "NOT OK: $name hit without message [$pat]:"; cat "$TMP/$name.err"; FAIL_COUNT=$((FAIL_COUNT+1))
    else
      echo "ok: $name (hit as expected)"; PASS=$((PASS+1))
    fi
  fi
}

# 1. plain brief is clean
expect_clean "plain" "Fix the landing page hero. See .agents/skills/executor-dispatch for the flow."
# 2. REGRESSION: task-intake must NOT match sk- pattern (contains "sk-intake")
expect_clean "task-intake-clean" "Run .agents/skills/task-intake for ticket abc-123."
# 3. REGRESSION: risk-log must NOT match sk- pattern (contains "sk-log")
expect_clean "risk-log-clean" "Write a risk-log line to RISK-LOG.md."
# 4. short sk- prefix is clean (under 20 chars)
expect_clean "sk-short-clean" "Use sk-abc123 for the demo placeholder."
# 5. real API key hits (>=20 chars after sk-)
expect_hit "sk-long-hit" "api_key_prefix" "Deploy with sk-abcdefghij1234567890XYZ in env."
# 6. exactly 20 chars hits (boundary)
expect_hit "sk-20-hit" "api_key_prefix" "Key sk-abcdefghij1234567890 here."
# 7. 19 chars is clean (boundary)
expect_clean "sk-19-clean" "Key sk-abcdefghij123456789 here."
# 7b. OpenAI project key hits (hyphen in suffix)
expect_hit "sk-proj-hit" "api_key_prefix" "Key sk-proj-abcdefghij1234567890XYZ here."
# 7c. Anthropic key hits (hyphen in suffix)
expect_hit "sk-ant-hit" "api_key_prefix" "Key sk-ant-abcdefghij1234567890XYZ here."
# 8. github pat hits
expect_hit "ghp-hit" "github_pat_prefix" "Token ghp_abcDEF1234567890 here."
# 9. private key hits
expect_hit "pkey-hit" "private_key" "-----BEGIN PRIVATE KEY-----"
# 10. Authorization header hits
expect_hit "auth-header-hit" "Authorization_header" "Authorization: Bearer abc"
# 11. bearer token hits (runtime-constructed mixed-charset token, no
# literal secret in this fixture)
BEARER_TOKEN="$(printf 'Ab3'; printf 'xY9%.0s' $(seq 1 8))"
expect_hit "bearer-hit" "bearer_token" "header value: Bearer ${BEARER_TOKEN}"
expect_hit "bearer-header-hit" "bearer_token" "Authorization: Bearer ${BEARER_TOKEN}"
# 11b. S3 FP tighten: ordinary prose using the word for token-carried
# auth followed by a common noun/short word stays clean.
expect_clean "bearer-prose-clean" "Bearer token authentication and bearer bonds are ordinary English prose terms here."
expect_clean "bearer-prose-short-clean" "a bearer shares certificate and bearer instruments are described in this paragraph"
# 11c. S3 DSN-with-password hits (runtime-constructed; no literal secret).
DSN_PASS="$(printf 'pA'; printf 's5%.0s' $(seq 1 8))"
DB_SCHEME="$(printf 'post'; printf 'gres')"
DB_USER="$(printf 'app'; printf 'user')"
expect_hit "db-dsn-hit" "db_dsn_password" "connect to ${DB_SCHEME}://${DB_USER}:${DSN_PASS}@db.internal/app for the run"
expect_clean "db-dsn-no-password-clean" "postgres://db.internal/app and redis://cache.internal:6379 are passwordless DSNs in prose"
MONGO_SCHEME="$(printf 'mongo'; printf 'db+srv')"
REDIS_SCHEME="$(printf 'red'; printf 'is')"
expect_hit "db-dsn-mongodb-srv-hit" "db_dsn_password" "connect to ${MONGO_SCHEME}://${DB_USER}:${DSN_PASS}@cluster.example.net/app for the run"
expect_hit "db-dsn-redis-empty-user-hit" "db_dsn_password" "connect to ${REDIS_SCHEME}://:${DSN_PASS}@cache.internal/0 for the run"
expect_clean "db-dsn-user-no-password-clean" "connect to ${REDIS_SCHEME}://${DB_USER}@cache.internal/0 for the run"
expect_clean "db-dsn-host-no-password-clean" "connect to ${MONGO_SCHEME}://cluster.example.net/app for the run"
# 12. file-arg mode: clean file passes
printf 'plain brief\n' >"$TMP/clean.txt"
if bash "$CHECK" "$TMP/clean.txt" >/dev/null 2>"$TMP/file-clean.err"; then
  echo "ok: file-clean (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: file-clean should PASS:"; cat "$TMP/file-clean.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 13. file-arg mode: task-intake file is clean (regression via file path)
printf 'run task-intake then risk-log\n' >"$TMP/skills.txt"
if bash "$CHECK" "$TMP/skills.txt" >/dev/null 2>"$TMP/file-skills.err"; then
  echo "ok: file-skills-clean (pass as expected)"; PASS=$((PASS+1))
else
  echo "NOT OK: file-skills should PASS:"; cat "$TMP/file-skills.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 14. file-arg mode: key file hits
printf 'key sk-abcdefghij1234567890XYZ\n' >"$TMP/key.txt"
if bash "$CHECK" "$TMP/key.txt" >/dev/null 2>"$TMP/file-key.err"; then
  echo "NOT OK: file-key should HIT but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: file-key (hit as expected)"; PASS=$((PASS+1))
fi

# 15. grep failure (exit >=2) must fail closed, never report clean.
mkdir -p "$TMP/fakebin"
printf '#!/bin/sh\nexit 2\n' >"$TMP/fakebin/grep"; chmod +x "$TMP/fakebin/grep"
grep_rc=0
printf 'ghp_abcdefghijklmnopqrstuvwxyz0123456789\n' | PATH="$TMP/fakebin:$PATH" bash "$CHECK" >/dev/null 2>"$TMP/grep-fail.err" || grep_rc=$?
if [ "$grep_rc" -eq 2 ] && grep -q "scanner error\|grep error" "$TMP/grep-fail.err"; then
  echo "ok: grep-failure-fails-closed (exit 2)"; PASS=$((PASS+1))
else
  echo "NOT OK: grep-failure want exit 2 + scanner-error msg, got rc=$grep_rc:"; cat "$TMP/grep-fail.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 15b. File-arg path also fails closed on scanner error (exit 2).
printf 'ghp_abcdefghijklmnopqrstuvwxyz0123456789\n' >"$TMP/grep-fail.txt"
file_rc=0
PATH="$TMP/fakebin:$PATH" bash "$CHECK" "$TMP/grep-fail.txt" >/dev/null 2>"$TMP/grep-fail-file.err" || file_rc=$?
if [ "$file_rc" -eq 2 ]; then
  echo "ok: grep-file-failure-fails-closed (exit 2)"; PASS=$((PASS+1))
else
  echo "NOT OK: grep-file-failure want exit 2, got rc=$file_rc:"; cat "$TMP/grep-fail-file.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
# 15c. Stripe prefix needs a word boundary: risk_test_plan must stay clean.
expect_clean "stripe-word-boundary" "run the risk_test_plan and network_test_env checks"

# 16. Extended provider prefixes hit.
expect_hit "ghs-prefix" "github_server_token" "token ghs_abcdefghijklmnopqrstuvwxyz0123456789"
expect_hit "npm-prefix" "npm_token" "token npm_abcdefghijklmnopqrstuvwxyz012345"
expect_hit "google-prefix" "google_api_key" "key AIzaabcdefghijklmnopqrstuvwxyz0123456789"
expect_hit "stripe-prefix" "stripe_key" "key sk_""live_abcdefghijklmnopqrstuvwxyz0123"
expect_hit "gitlab-prefix" "gitlab_token" "token glpat-abcdefghijklmnopqrstuvwxyz01"

# 16b. Prefixes embedded mid-word (no word boundary) must NOT hit.
expect_clean "ghs-midword-clean" "identifier xghs_abcdefghijklmnopqrstuvwxyz0123 in logs"
expect_clean "npm-midword-clean" "value anpm_abcdefghijklmnopqrstuvwxyz0123 in config"
expect_clean "google-midword-clean" "hash xxAIzaabcdefghijklmnopqrstuvwxyz0123 in data"
expect_clean "ghp-midword-clean" "word aghp_abcDEF1234567890 in text"
expect_clean "akia-midword-clean" "id XAKIAIOSFODNN7EXAMPLE in report"

# 17. Clean brief still passes with extended patterns.
expect_clean "clean-extended" "run the build then review the diff"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
