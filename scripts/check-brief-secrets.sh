#!/usr/bin/env bash
# Scan a brief (stdin or file args) for secret patterns. Fail-closed for dispatch.
# Usage: check-brief-secrets.sh [FILE...] < stdin
#   No args: reads stdin. Args: scans each file.
# Hits: token prefixes, Authorization headers, bearer tokens, private keys,
#   bash -x / set -x trace flags (leak vectors), password assignments.
# Exit: 0 clean, 1 hits found, 2 usage error. Never prints secret values;
#   prints file:line and redacted pattern name only.
set -euo pipefail

fail_usage() { echo "check-brief-secrets: FAIL: $*" >&2; exit 2; }
hit() { echo "check-brief-secrets: HIT: $1 (pattern: $2)" >&2; }

PATTERNS=(
  'ghp_[A-Za-z0-9]+@@github_pat_prefix'
  'gho_[A-Za-z0-9]+@@github_oauth_prefix'
  'github_pat_[A-Za-z0-9_]+@@github_finegrained_prefix'
  '\bsk-[A-Za-z0-9_-]{20,}@@api_key_prefix'
  'xox[bpas]-[A-Za-z0-9-]+@@slack_token_prefix'
  'AKIA[0-9A-Z]+@@aws_access_key'
  '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----@@private_key'
  '[Aa]uthorization[[:space:]]*:@@Authorization_header'
  '[Bb]earer [A-Za-z0-9._~+/-]+@@bearer_token'
  'bash[[:space:]]+-x@@bash_trace_flag'
  'set[[:space:]]+(-x|[+-]o[[:space:]]+xtrace)@@shell_xtrace'
  '(?i)password[[:space:]]*[:=][[:space:]]*\S+@@password_assignment'
  '(?i)api[_-]?key[[:space:]]*[:=][[:space:]]*\S+@@apikey_assignment'
  '(?i)secret[[:space:]]*[:=][[:space:]]*\S+@@secret_assignment'
)

scan_stream() { # $1=label, reads stdin
  local label="$1" groups=0
  local tmp
  tmp="$(mktemp /tmp/check-brief-secrets.XXXXXX)" || { echo "check-brief-secrets: FAIL: no tmp" >&2; return 1; }
  cat >"$tmp"
  for entry in "${PATTERNS[@]}"; do
    local re="${entry%%@@*}" name="${entry##*@@}"
    local lines
    lines="$(grep -a -P -n -e "$re" "$tmp" 2>/dev/null | cut -d: -f1 || true)"
    if [ -n "$lines" ]; then
      while IFS= read -r ln; do
        [ -n "$ln" ] || continue
        hit "$label:$ln" "$name"
      done <<<"$lines"
      groups=$((groups+1))
    fi
  done
  rm -f "$tmp"
  [ "$groups" -eq 0 ]
}

TOTAL=0
if [ "$#" -eq 0 ]; then
  if [ -t 0 ]; then
    fail_usage "no FILE args and stdin is a TTY; pipe a brief or pass files"
  fi
  if scan_stream "stdin"; then
    echo "check-brief-secrets: PASS: stdin clean"
  else
    TOTAL=$((TOTAL+1))
  fi
else
  for f in "$@"; do
    [ -f "$f" ] || { echo "check-brief-secrets: FAIL: no such file: $f" >&2; exit 2; }
    if scan_stream "$f" <"$f"; then
      echo "check-brief-secrets: PASS: $f clean"
    else
      TOTAL=$((TOTAL+1))
    fi
  done
fi

if [ "$TOTAL" -gt 0 ]; then
  echo "check-brief-secrets: FAIL: $TOTAL input(s) hit; strip secrets before dispatch" >&2
  exit 1
fi
echo "check-brief-secrets: PASS: no secrets found"
