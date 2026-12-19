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
# 11. bearer token hits
expect_hit "bearer-hit" "bearer_token" "Bearer abcDEF123._~+/-xyz"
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
if printf 'ghp_abcdefghijklmnopqrstuvwxyz0123456789\n' | PATH="$TMP/fakebin:$PATH" bash "$CHECK" >/dev/null 2>"$TMP/grep-fail.err"; then
  echo "NOT OK: grep-failure should FAIL but passed"; FAIL_COUNT=$((FAIL_COUNT+1))
elif grep -q "scanner error\|grep error" "$TMP/grep-fail.err"; then
  echo "ok: grep-failure-fails-closed"; PASS=$((PASS+1))
else
  echo "NOT OK: grep-failure wrong stderr:"; cat "$TMP/grep-fail.err"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 16. Extended provider prefixes hit.
expect_hit "ghs-prefix" "github_server_token" "token ghs_abcdefghijklmnopqrstuvwxyz0123456789"
expect_hit "npm-prefix" "npm_token" "token npm_abcdefghijklmnopqrstuvwxyz012345"
expect_hit "google-prefix" "google_api_key" "key AIzaabcdefghijklmnopqrstuvwxyz0123456789"
expect_hit "stripe-prefix" "stripe_key" "key sk_""live_abcdefghijklmnopqrstuvwxyz0123"
expect_hit "gitlab-prefix" "gitlab_token" "token glpat-abcdefghijklmnopqrstuvwxyz01"

# 17. Clean brief still passes with extended patterns.
expect_clean "clean-extended" "run the build then review the diff"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
