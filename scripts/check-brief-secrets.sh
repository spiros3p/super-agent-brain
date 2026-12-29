#!/usr/bin/env bash
# Scan a brief (stdin or file args) for secret patterns. Fail-closed for dispatch.
# Usage: check-brief-secrets.sh [FILE...] < stdin
#   No args: reads stdin. Args: scans each file.
# Hits: token prefixes, Authorization headers, bearer tokens, private keys,
#   bash -x / set -x trace flags (leak vectors), password assignments.
# Exit: 0 clean, 1 hits found, 2 usage/scanner error (fail-closed, never clean on error).
#   Never prints secret values;
#   prints file:line and redacted pattern name only.
set -euo pipefail

fail_usage() { echo "check-brief-secrets: FAIL: $*" >&2; exit 2; }
hit() { echo "check-brief-secrets: HIT: $1 (pattern: $2)" >&2; }

PATTERNS=(
  '\bghp_[A-Za-z0-9]+@@github_pat_prefix'
  '\bgho_[A-Za-z0-9]+@@github_oauth_prefix'
  '\bghs_[A-Za-z0-9]+@@github_server_token_prefix'
  '\bgithub_pat_[A-Za-z0-9_]+@@github_finegrained_prefix'
  '\bglpat-[A-Za-z0-9_-]+@@gitlab_token_prefix'
  '\bsk-[A-Za-z0-9_-]{20,}@@api_key_prefix'
  '\b(sk|rk)_(live|test)_[A-Za-z0-9]+@@stripe_key_prefix'
  '\bnpm_[A-Za-z0-9]+@@npm_token_prefix'
  '\bAIza[0-9A-Za-z_-]+@@google_api_key_prefix'
  '\bdop_v1_[A-Za-z0-9]+@@digitalocean_token_prefix'
  '\bxox[bpas]-[A-Za-z0-9-]+@@slack_token_prefix'
  '\bAKIA[0-9A-Z]+@@aws_access_key'
  '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----@@private_key'
  '[Aa]uthorization[[:space:]]*:@@Authorization_header'
  '[Bb]earer[[:space:]]+(?=[A-Za-z0-9._~+/-]{20,})(?=[A-Za-z0-9._~+/-]*[0-9])(?=[A-Za-z0-9._~+/-]*[a-z])(?=[A-Za-z0-9._~+/-]*[A-Z])[A-Za-z0-9._~+/-]{20,}@@bearer_token'
  '\b(postgres|postgresql|mysql|mongodb\+srv|mongo|mongodb|redis|rediss|amqp|amqps)://[^\s/:@]*:[^\s/@]+@[^\s/]+@@db_dsn_password'
  'bash[[:space:]]+-x@@bash_trace_flag'
  'set[[:space:]]+(-x|[+-]o[[:space:]]+xtrace)@@shell_xtrace'
  '(?i)password[[:space:]]*[:=][[:space:]]*\S+@@password_assignment'
  '(?i)api[_-]?key[[:space:]]*[:=][[:space:]]*\S+@@apikey_assignment'
  '(?i)secret[[:space:]]*[:=][[:space:]]*\S+@@secret_assignment'
)

scan_stream() { # $1=label, reads stdin. Returns 0 clean, 1 hits, 2 scanner error.
  local label="$1" groups=0
  local tmp
  tmp="$(mktemp /tmp/check-brief-secrets.XXXXXX)" || { echo "check-brief-secrets: FAIL: no tmp" >&2; return 2; }
  chmod 600 "$tmp" 2>/dev/null || true
  cat >"$tmp"
  for entry in "${PATTERNS[@]}"; do
    local re="${entry%%@@*}" name="${entry##*@@}"
    local lines="" grep_rc=0
    lines="$(grep -a -P -n -e "$re" "$tmp" | cut -d: -f1)" || grep_rc=$?
    if [ "$grep_rc" -ge 2 ]; then
      echo "check-brief-secrets: FAIL: grep error (exit $grep_rc) scanning $label; refusing to report clean" >&2
      rm -f "$tmp"
      return 2
    fi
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
  src=0; scan_stream "stdin" || src=$?
  case "$src" in
    0) echo "check-brief-secrets: PASS: stdin clean" ;;
    1) TOTAL=$((TOTAL+1)) ;;
    *) echo "check-brief-secrets: FAIL: scanner error; refusing to report clean" >&2; exit 2 ;;
  esac
else
  for f in "$@"; do
    [ -f "$f" ] || { echo "check-brief-secrets: FAIL: no such file: $f" >&2; exit 2; }
    src=0; scan_stream "$f" <"$f" || src=$?
    case "$src" in
      0) echo "check-brief-secrets: PASS: $f clean" ;;
      1) TOTAL=$((TOTAL+1)) ;;
      *) echo "check-brief-secrets: FAIL: scanner error on $f; refusing to report clean" >&2; exit 2 ;;
    esac
  done
fi

if [ "$TOTAL" -gt 0 ]; then
  echo "check-brief-secrets: FAIL: $TOTAL input(s) hit; strip secrets before dispatch" >&2
  exit 1
fi
echo "check-brief-secrets: PASS: no secrets found"
