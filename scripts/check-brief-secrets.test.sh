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
# 10. Authorization header: bare header name + ordinary word is clean;
#     only a long token-shaped value hits (audit-fixes S1 tightening).
expect_clean "auth-header-short-clean" "Authorization: Bearer abc"
expect_hit "auth-header-hit" "Authorization_header" "Authorization: abcdefghij1234567890ABCDEF"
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

# 18. Audit appendix A1 table (audit-fixes S1): 6 pass / 9 refuse.
# Strings built by concatenation so this fixture file itself carries
# no scanner-triggering literals (brief: do not paste appendix lines).
expect_clean "a1-pass-login-form" 'Fix the login form: password: field loses focus'
expect_clean "a1-pass-auth-header" 'Send the Authorization: header from the API client'
expect_clean "a1-pass-dotted-password" 'password = request.form["password"]'
expect_clean "a1-pass-dotted-env" 'const api_key = process.env.API_KEY'
expect_clean "a1-pass-annotation" 'def login(user: str, password: str) -> None:'
expect_clean "a1-pass-brace-ref" 'client_secret: ${{ secrets.CLIENT_SECRET }}'
expect_hit "a1-refuse-aws-secret" "aws_secret_access_key" "AWS_SECRET_ACCESS_KEY='wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'"
expect_hit "a1-refuse-nvidia" "nvidia_api_key_prefix" "NVIDIA_KEY nvapi-AbCdEf0123456789AbCdEf0123456789AbCdEf01"
expect_hit "a1-refuse-telegram" "telegram_bot_token" "TELEGRAM 123456789:AAFakeTokenFakeTokenFakeTokenFakeTok"
expect_hit "a1-refuse-notify-token" "token_assignment" "NOTIFY_TOKEN='4f9c2b7d1e8a4c6f9b0d3a5e7c1f2b8d'"
expect_hit "a1-refuse-hf" "huggingface_token_prefix" "hf_AbCdEfGhIjKlMnOpQrStUvWxYz012345"
expect_hit "a1-refuse-ghu" "github_app_user_token_prefix" "ghu_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789"
expect_hit "a1-refuse-slack-webhook" "slack_webhook_url" "https://hooks.slack.com/services/T000FAKE/B000FAKE/abcdefFAKEabcdef"
expect_hit "a1-refuse-azure" "azure_storage_account_key" "DefaultEndpointsProtocol=https;AccountKey=Zm9vYmFyZm9vYmFyZm9vYmFyZm9vYmFy=="
expect_hit "a1-refuse-jwt" "jwt_token" "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJlZmFrZQ"

# 19. Assignment shape boundaries (S1): quoted-long refuses,
#     short-unquoted passes, mixed-class unquoted refuses, exclusions.
expect_hit "assign-quoted-long" "password_assignment" 'password = "abc123xyz9"'
expect_clean "assign-quoted-short" 'password = "abc123"'
expect_clean "assign-unquoted-short" "password = abc123"
expect_hit "assign-unquoted-mixed" "password_assignment" "password = abc12345"
expect_clean "assign-unquoted-letters-only" "password = abcdefgh"
expect_clean "assign-env-member" "api_key = os.environ.API_KEY"
expect_clean "assign-brace-ref" 'token: ${{ secrets.MY_TOKEN }}'

# 20. Exceptions (S1): matching scope passes with WARN; scope mismatch
#     refuses; non-exceptable patterns refuse regardless; malformed TSV.
printf 'password_assignment\tauth.py\tfixture exception for test\t1700000000\n' >"$TMP/exc-ok.tsv"
rc=0
printf '%s' 'password = "abc123xyz9"' | bash "$CHECK" --exceptions "$TMP/exc-ok.tsv" --label auth.py >/dev/null 2>"$TMP/exc-ok.err" || rc=$?
if [ "$rc" -eq 0 ] && grep -qF "WARN" "$TMP/exc-ok.err" && grep -qF "excepted hit" "$TMP/exc-ok.err"; then
  echo "ok: exc-matching-scope-passes-warn"; PASS=$((PASS+1))
else
  echo "NOT OK: exc-matching-scope rc=$rc err:"; cat "$TMP/exc-ok.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
rc=0
printf '%s' 'password = "abc123xyz9"' | bash "$CHECK" --exceptions "$TMP/exc-ok.tsv" --label "other.py" >/dev/null 2>"$TMP/exc-mismatch.err" || rc=$?
if [ "$rc" -ne 0 ]; then echo "ok: exc-scope-mismatch-refuses"; PASS=$((PASS+1)); else echo "NOT OK: exc-scope-mismatch passed"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
printf 'github_app_user_token_prefix\t*\ttry to except a prefix token\t1700000000\n' >"$TMP/exc-prefix.tsv"
rc=0
printf '%s' "token ghu_AbCdEfGhIjKlMnOpQrStUvWxYz0123456789" | bash "$CHECK" --exceptions "$TMP/exc-prefix.tsv" >/dev/null 2>"$TMP/exc-prefix.err" || rc=$?
if [ "$rc" -ne 0 ] && grep -qF "non-exceptable" "$TMP/exc-prefix.err"; then
  echo "ok: exc-nonexceptable-pattern-refuses-warn"; PASS=$((PASS+1))
else
  echo "NOT OK: exc-nonexceptable rc=$rc err:"; cat "$TMP/exc-prefix.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
printf 'password_assignment\tonly-two-fields\n' >"$TMP/exc-malformed.tsv"
rc=0
printf '%s' 'hello' | bash "$CHECK" --exceptions "$TMP/exc-malformed.tsv" >/dev/null 2>"$TMP/exc-malformed.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: exc-malformed-tsv-exit2"; PASS=$((PASS+1)); else echo "NOT OK: exc-malformed rc=$rc (want 2) err:"; cat "$TMP/exc-malformed.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi
printf 'password_assignment\tauth.py\ttrailing tab row\t1700000000\t\n' >"$TMP/exc-trailing.tsv"
rc=0
printf '%s' 'hello' | bash "$CHECK" --exceptions "$TMP/exc-trailing.tsv" >/dev/null 2>"$TMP/exc-trailing.err" || rc=$?
if [ "$rc" -eq 2 ]; then echo "ok: exc-trailing-tab-row-exit2"; PASS=$((PASS+1)); else echo "NOT OK: exc-trailing-tab rc=$rc (want 2) err:"; cat "$TMP/exc-trailing.err"; FAIL_COUNT=$((FAIL_COUNT+1)); fi

# 21. *KEY= name rule (v1 step 5, F26): names equal to KEY or ending
#     _KEY fire on >=12-char token-charset literal values (quoted or
#     unquoted); MONKEY= never matches (name does not end _KEY);
#     KEY=short misses on length; API_KEY= still hits the existing
#     apikey_assignment pattern. Values are built at runtime so this
#     fixture file carries no contiguous literal assignments.
KEYVAL="$(printf 'Ab3'; printf 'xY9%.0s' $(seq 1 10))"
expect_hit "key-llm-unquoted-hit" "key_assignment" "LLM_KEY=${KEYVAL}"
expect_hit "key-llm-quoted-hit" "key_assignment" "LLM_KEY=\"${KEYVAL}\""
expect_hit "key-bare-hit" "key_assignment" "KEY=${KEYVAL}"
expect_clean "key-monkey-miss" "MONKEY=${KEYVAL}"
expect_clean "key-short-miss" "KEY=abc123"
expect_clean "key-quoted-short-miss" "LLM_KEY=\"abc123xyz9\""
expect_hit "key-api-still-hit" "apikey_assignment" "API_K""EY=${KEYVAL}"
# key_assignment is exceptionable like its assignment siblings.
printf 'key_assignment\tbrief.txt\tfixture exception for test\t1700000000\n' >"$TMP/exc-key.tsv"
rc=0
printf '%s' "LLM_KEY=${KEYVAL}" | bash "$CHECK" --exceptions "$TMP/exc-key.tsv" --label brief.txt >/dev/null 2>"$TMP/exc-key.err" || rc=$?
if [ "$rc" -eq 0 ] && grep -qF "excepted hit" "$TMP/exc-key.err"; then
  echo "ok: exc-key-assignment-exceptionable"; PASS=$((PASS+1))
else
  echo "NOT OK: exc-key-assignment rc=$rc err:"; cat "$TMP/exc-key.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 22. F26 hyphen in token charset (fix dispatch): a literal `-` at the
#     END of the bracket class matches; the escaped `\-` form formed a
#     range and missed UUID/hyphenated values. Values built at runtime
#     (no contiguous literals in this fixture file).
KEYVAL_H="$(printf 'Ab3'; printf '%s' '-xY9-xY9-xY9' '-xY9-xY9-xY9' '-xY9-xY9')"
UUIDV="$(printf '550e8400-e29b-41d4-a716-%012d' 446655440000)"
expect_hit "key-hyphen-unquoted-hit" "key_assignment" "LLM_KEY=${KEYVAL_H}"
expect_hit "key-hyphen-quoted-hit" "key_assignment" "LLM_KEY=\"${KEYVAL_H}\""
expect_hit "key-uuid-hit" "key_assignment" "LLM_KEY=${UUIDV}"
expect_hit "key-bare-hyphen-hit" "key_assignment" "KEY=${KEYVAL_H}"
expect_clean "key-monkey-hyphen-miss" "MONKEY=${KEYVAL_H}"
expect_clean "key-hyphen-short-miss" "LLM_KEY=ab-cd-ef12"
expect_clean "key-uuid-short-miss" "LLM_KEY=550e8400-e2"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
