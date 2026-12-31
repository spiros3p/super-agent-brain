#!/usr/bin/env bash
# Scan a brief (stdin or file args) for secret patterns. Fail-closed for dispatch.
# Usage: check-brief-secrets.sh [--exceptions <file>] [--label <label>] [FILE...] < stdin
#   No FILE args: reads stdin (label 'stdin' unless --label given).
#   --exceptions: TSV exception rows (pattern_name, scope_glob, reason,
#     added_epoch; #-comment/blank lines skipped; malformed rows exit 2).
#     Default: scripts/secret-exceptions.tsv beside this script if present.
#     Token-prefix / private-key / bearer / DSN-password patterns are
#     NON-EXCEPTABLE: a matching exception row WARNs but still counts.
# Hits: token prefixes, Authorization headers (long-token values only),
#   bearer tokens, private keys, bash -x / set -x trace flags (leak
#   vectors), assignment-family secrets (password/api-key/secret/token
#   names fire only on literal-secret value shapes — quoted 10+ or
#   unquoted 8+ mixed letter+digit; dotted/bracket/$-ref values excluded;
#   v1 step 5 F26: names equal to KEY or ending _KEY (MONKEY= never
#   matches) fire only on >=12-char token-charset literal values,
#   quoted or unquoted. key_assignment is exceptionable, like its
#   password/api_key/secret/token siblings).
# Exit: 0 clean, 1 hits found, 2 usage/scanner error (fail-closed, never clean on error).
#   Never prints secret values;
#   prints file:line and redacted pattern name only.
set -euo pipefail

fail_usage() { echo "check-brief-secrets: FAIL: $*" >&2; exit 2; }
hit() { echo "check-brief-secrets: HIT: $1 (pattern: $2)" >&2; }
warn_excepted() { echo "check-brief-secrets: WARN: excepted hit $1 (pattern: $2, scope: $3)" >&2; }
warn_nonexceptable() { echo "check-brief-secrets: WARN: exception ignored for non-exceptable pattern $2 at $1" >&2; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

EXCEPTIONS_FILE=""
LABEL_OVERRIDE=""
FILES=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --exceptions)
      [ "$#" -ge 2 ] || fail_usage "--exceptions needs a value"
      EXCEPTIONS_FILE="$2"; shift 2 ;;
    --label)
      [ "$#" -ge 2 ] || fail_usage "--label needs a value"
      LABEL_OVERRIDE="$2"; shift 2 ;;
    *)
      FILES+=("$1"); shift ;;
  esac
done
if [ -z "$EXCEPTIONS_FILE" ] && [ -r "$SCRIPT_DIR/secret-exceptions.tsv" ]; then
  EXCEPTIONS_FILE="$SCRIPT_DIR/secret-exceptions.tsv"
fi

# Exceptions ledger (audit-fixes S1): tab-separated
# pattern_name / scope_glob / reason / added_epoch. Malformed rows
# (field count != 4) fail closed exit 2 before any scanning.
EXC_PATTERN=(); EXC_SCOPE=()
if [ -n "$EXCEPTIONS_FILE" ]; then
  [ -r "$EXCEPTIONS_FILE" ] || fail_usage "cannot read exceptions file: $EXCEPTIONS_FILE"
  _exc_ln=0
  while IFS= read -r _exc_raw || [ -n "${_exc_raw:-}" ]; do
    _exc_ln=$((_exc_ln+1))
    case "$_exc_raw" in
      ''|'#'*) continue ;;
    esac
    # Strict field count on RAW tabs first: exactly 3 tabs (4 fields) —
    # a trailing-tab 5-field row is malformed even though field-splitting
    # would silently drop the empty tail.
    _exc_tabs="$(printf '%s' "$_exc_raw" | tr -cd '\t' | wc -c | tr -d ' ')"
    if [ "$_exc_tabs" != "3" ]; then
      fail_usage "malformed exceptions row at $EXCEPTIONS_FILE:$_exc_ln (want exactly 3 tabs / 4 fields)"
    fi
    IFS=$'\t' read -r _exc_pat _exc_scope _exc_reason _exc_epoch <<<"$_exc_raw"
    EXC_PATTERN+=("$_exc_pat")
    EXC_SCOPE+=("$_exc_scope")
  done <"$EXCEPTIONS_FILE"
fi

_non_exceptable() { # <pattern-name>: rc0 when an exception can never apply
  case "$1" in
    github_pat_prefix|github_oauth_prefix|github_server_token_prefix|github_app_user_token_prefix|github_finegrained_prefix|gitlab_token_prefix|api_key_prefix|stripe_key_prefix|npm_token_prefix|google_api_key_prefix|digitalocean_token_prefix|slack_token_prefix|slack_webhook_url|aws_access_key|aws_secret_access_key|nvidia_api_key_prefix|huggingface_token_prefix|telegram_bot_token|azure_storage_account_key|jwt_token|private_key|bearer_token|db_dsn_password) return 0 ;;
  esac
  return 1
}

_exc_scope_match() { # <pattern> <label>: prints matching scope glob or nothing
  local _pat="$1" _label="$2" _i
  for (( _i=0; _i<${#EXC_PATTERN[@]}; _i++ )); do
    if [ "${EXC_PATTERN[$_i]}" = "$_pat" ]; then
      # shellcheck disable=SC2254 # scope is an intentional shell glob
      case "$_label" in
        ${EXC_SCOPE[$_i]}) printf '%s' "${EXC_SCOPE[$_i]}"; return 0 ;;
      esac
    fi
  done
  return 1
}

PATTERNS=(
  '\bghp_[A-Za-z0-9]+@@github_pat_prefix'
  '\bgho_[A-Za-z0-9]+@@github_oauth_prefix'
  '\bghs_[A-Za-z0-9]+@@github_server_token_prefix'
  '\bghu_[A-Za-z0-9]+@@github_app_user_token_prefix'
  '\bgithub_pat_[A-Za-z0-9_]+@@github_finegrained_prefix'
  '\bglpat-[A-Za-z0-9_-]+@@gitlab_token_prefix'
  '\bsk-[A-Za-z0-9_-]{20,}@@api_key_prefix'
  '\b(sk|rk)_(live|test)_[A-Za-z0-9]+@@stripe_key_prefix'
  '\bnpm_[A-Za-z0-9]+@@npm_token_prefix'
  '\bAIza[0-9A-Za-z_-]+@@google_api_key_prefix'
  '\bdop_v1_[A-Za-z0-9]+@@digitalocean_token_prefix'
  '\bxox[bpas]-[A-Za-z0-9-]+@@slack_token_prefix'
  '\bAKIA[0-9A-Z]+@@aws_access_key'
  '\bnvapi-[A-Za-z0-9_-]{20,}@@nvidia_api_key_prefix'
  '\bhf_[A-Za-z0-9]{20,}@@huggingface_token_prefix'
  '\b[0-9]{8,10}:[A-Za-z0-9_-]{30,}@@telegram_bot_token'
  'https://hooks\.slack\.com/services/T[A-Za-z0-9_]+/B[A-Za-z0-9_]+/[A-Za-z0-9]+@@slack_webhook_url'
  '(?i)AccountKey[[:space:]]*=[[:space:]]*[A-Za-z0-9+/=]{20,}@@azure_storage_account_key'
  '\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}@@jwt_token'
  '(?i)(aws[_-]?secret|secret[_-]?access[_-]?key)[A-Za-z0-9_]*[[:space:]]*[:=][[:space:]]*["'\'']?[A-Za-z0-9/+=]{40}["'\'']?@@aws_secret_access_key'
  '-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----@@private_key'
  '[Aa]uthorization[[:space:]]*:[[:space:]]*"?[A-Za-z0-9._~+/-]{20,}@@Authorization_header'
  '[Bb]earer[[:space:]]+(?=[A-Za-z0-9._~+/-]{20,})(?=[A-Za-z0-9._~+/-]*[0-9])(?=[A-Za-z0-9._~+/-]*[a-z])(?=[A-Za-z0-9._~+/-]*[A-Z])[A-Za-z0-9._~+/-]{20,}@@bearer_token'
  '\b(postgres|postgresql|mysql|mongodb\+srv|mongo|mongodb|redis|rediss|amqp|amqps)://[^\s/:@]*:[^\s/@]+@[^\s/]+@@db_dsn_password'
  'bash[[:space:]]+-x@@bash_trace_flag'
  'set[[:space:]]+(-x|[+-]o[[:space:]]+xtrace)@@shell_xtrace'
)

_report_hit() { # <label:line> <pattern>: exception-aware reporting; rc0 when counted as hit
  local _where="$1" _name="$2" _scope=""
  _scope="$(_exc_scope_match "$_name" "${_where%%:*}")"
  if [ -n "$_scope" ]; then
    if _non_exceptable "$_name"; then
      warn_nonexceptable "$_where" "$_name"
      hit "$_where" "$_name"
      return 0
    fi
    warn_excepted "$_where" "$_name" "$_scope"
    return 1
  fi
  hit "$_where" "$_name"
  return 0
}

scan_assignments() { # $1=label, $2=tmpfile. Assignment-family shape scan (S1).
  local label="$1" tmp="$2" hits=0
  local lines="" grep_rc=0 _ln="" _content="" _rest="" _name="" _lname="" _pat="" _tok="" _q=""
  lines="$(grep -a -P -n -i -e '(password|api[_-]?key|secret|token|key)[[:space:]]*[:=]' "$tmp" | cut -d: -f1)" || grep_rc=$?
  if [ "$grep_rc" -ge 2 ]; then
    echo "check-brief-secrets: FAIL: grep error (exit $grep_rc) scanning $label; refusing to report clean" >&2
    return 2
  fi
  [ -n "$lines" ] || return 0
  while IFS= read -r _ln; do
    [ -n "$_ln" ] || continue
    _content="$(sed -n "${_ln}p" "$tmp")"
    _rest="$_content"
    local _guard=0
    while [ "$_guard" -lt 20 ] && [[ "$_rest" =~ ([A-Za-z_][A-Za-z0-9_-]*)[[:space:]]*[:=][[:space:]]*(.*)$ ]]; do
      _guard=$((_guard+1))
      _name="${BASH_REMATCH[1]}"
      local _after="${BASH_REMATCH[2]}"
      _lname="$(printf '%s' "$_name" | tr '[:upper:]' '[:lower:]')"
      _pat=""
      case "$_lname" in
        *password*) _pat="password_assignment" ;;
        *api-key*|*api_key*|*apikey*) _pat="apikey_assignment" ;;
        *secret*) _pat="secret_assignment" ;;
        *token*) _pat="token_assignment" ;;
        *_key|key) _pat="key_assignment" ;;
      esac
      if [ -n "$_pat" ]; then
        case "${_after:0:1}" in
          '"'|"'")
            _q="${_after:0:1}"
            local _body="${_after:1}"
            local _val="${_body%%$_q*}"
            if [ "$_pat" = "key_assignment" ]; then
              # F26: >=12 chars of token-ish charset only.
              if [[ "$_val" =~ ^[A-Za-z0-9_./+=\-~]{12,}$ ]]; then
                _report_hit "$label:$_ln" "$_pat" && hits=$((hits+1))
              fi
            elif [ "${#_val}" -ge 10 ]; then
              _report_hit "$label:$_ln" "$_pat" && hits=$((hits+1))
            fi
            ;;
          '$'*)
            : # dollar-prefixed / brace-expression reference: never a literal
            ;;
          *)
            _tok="${_after%%[[:space:]]*}"
            case "$_tok" in
              *'['*) : ;; # bracket/index expression
              *)
                if ! [[ "$_tok" =~ ^[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)+ ]]; then
                  if [ "$_pat" = "key_assignment" ]; then
                    # F26: >=12 chars of token-ish charset only.
                    if [[ "$_tok" =~ ^[A-Za-z0-9_./+=\-~]{12,}$ ]]; then
                      _report_hit "$label:$_ln" "$_pat" && hits=$((hits+1))
                    fi
                  elif [ "${#_tok}" -ge 8 ] && [[ "$_tok" =~ [0-9] ]] && [[ "$_tok" =~ [A-Za-z] ]]; then
                    _report_hit "$label:$_ln" "$_pat" && hits=$((hits+1))
                  fi
                fi
                ;;
            esac
            ;;
        esac
      fi
      # advance past this assignment's value token for the next match
      _tok="${_after%%[[:space:]]*}"
      if [ "${#_tok}" -ge "${#_after}" ]; then
        break
      fi
      _rest="${_after:${#_tok}}"
    done
  done <<<"$lines"
  [ "$hits" -eq 0 ]
}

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
      local _any=0
      while IFS= read -r ln; do
        [ -n "$ln" ] || continue
        if _report_hit "$label:$ln" "$name"; then
          _any=1
        fi
      done <<<"$lines"
      [ "$_any" -eq 1 ] && groups=$((groups+1))
    fi
  done
  local _arc=0
  scan_assignments "$label" "$tmp" || _arc=$?
  rm -f "$tmp"
  if [ "$_arc" -eq 2 ]; then
    return 2
  fi
  if [ "$_arc" -eq 1 ]; then
    groups=$((groups+1))
  fi
  [ "$groups" -eq 0 ]
}

TOTAL=0
if [ "${#FILES[@]}" -eq 0 ]; then
  if [ -t 0 ]; then
    fail_usage "no FILE args and stdin is a TTY; pipe a brief or pass files"
  fi
  src=0; scan_stream "${LABEL_OVERRIDE:-stdin}" || src=$?
  case "$src" in
    0) echo "check-brief-secrets: PASS: stdin clean" ;;
    1) TOTAL=$((TOTAL+1)) ;;
    *) echo "check-brief-secrets: FAIL: scanner error; refusing to report clean" >&2; exit 2 ;;
  esac
else
  for f in "${FILES[@]}"; do
    [ -f "$f" ] || { echo "check-brief-secrets: FAIL: no such file: $f" >&2; exit 2; }
    src=0; scan_stream "${LABEL_OVERRIDE:-$f}" <"$f" || src=$?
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
