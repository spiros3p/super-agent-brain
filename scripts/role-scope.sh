#!/bin/sh
# role-scope.sh - mechanical diff-scope gate for builder/designer/tester PRs.
# Sourced by pr-create.sh, pr-merge.sh, and check-pr-provenance.sh.
#
# Role identity is stamped in the PR footer ("- Role: <role>"). This library
# turns that identity into a path check against the committed repo config
# .opencode-scope.json:
#   {
#     "designer":       ["design/**", "assets/**"],
#     "tester":         ["tests/**", "e2e/**", "playwright.config.*"],
#     "build_forbidden":["tests/**", "e2e/**", "playwright.config.*"]
#   }
#   * designer: may only touch designer paths; no source code or HTML.
#   * tester:   may only touch tester paths (test config/fixtures/snapshots).
#   * build:    may not touch build_forbidden paths unless the ticket has an
#               audit-confirmed test-bug verdict (test bug, not code bug).
# Designer/tester PRs FAIL CLOSED when .opencode-scope.json is missing or
# invalid: the role cannot prove its boundary without it. Build with no
# config has no forbidden paths (unrestricted).
#
# Verdict ledger: <state>/verdicts.tsv with tab-separated columns
#   ts_epoch | ticket | verdict | audit_ref | note
# A build PR is cleared to touch build_forbidden paths only when a row exists
# for the ticket with verdict=test-bug and a non-empty audit_ref (the audits
# lane dispatch that confirmed the test itself was wrong).
#
# Glob syntax: "*" any run without "/", "**" any run including "/", "?" one
# character. Patterns match the full repo-relative path.
#
# Config path: callers pass an explicit file. Tests may override with
# ROLE_SCOPE_CONFIG; product callers use <repo-root>/.opencode-scope.json.

role_name_ok() { # <role>
  case "${1:-}" in
    build|designer|tester) return 0 ;;
    *) return 1 ;;
  esac
}

# role_scope_config_ok <file>: 0 when valid JSON object with at least one
# recognized role list and every item a safe non-empty one-line string.
role_scope_config_ok() {
  [ -f "${1:-}" ] || return 1
  python3 - "$1" <<'PY' >/dev/null 2>&1
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError):
    raise SystemExit(1)
if not isinstance(data, dict):
    raise SystemExit(1)
roles = ("designer", "tester", "build_forbidden")
found = False
for r in roles:
    if r not in data:
        continue
    found = True
    items = data[r]
    if not isinstance(items, list):
        raise SystemExit(1)
    for item in items:
        if not isinstance(item, str) or not item.strip():
            raise SystemExit(1)
        if any(c in item for c in ("\n", "\r", "\t")):
            raise SystemExit(1)
if not found:
    raise SystemExit(1)
raise SystemExit(0)
PY
}

# role_patterns <file> <role>: print one pattern per line (nothing if missing,
# invalid, or the role list is absent).
role_patterns() {
  _rp_file="${1:-}"; _rp_role="${2:-}"
  case "$_rp_role" in
    designer|tester|build_forbidden) ;;
    *) return 0 ;;
  esac
  role_scope_config_ok "$_rp_file" || return 0
  python3 - "$_rp_file" "$_rp_role" <<'PY' 2>/dev/null || true
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
items = data.get(sys.argv[2])
if isinstance(items, list):
    for item in items:
        if isinstance(item, str) and item.strip():
            print(item.strip())
PY
}

# glob_to_regex <pattern>: print an anchored ERE for grep -E.
glob_to_regex() {
  printf '%s' "$1" \
    | sed -e 's/[][\\.^$+(){}|]/\\&/g' \
          -e 's/\*\*/@@DOUBLE@@/g' \
          -e 's/\*/[^\/]*/g' \
          -e 's/@@DOUBLE@@/.*/g' \
          -e 's/?/./g'
}

role_path_allowed() { # <file> <role> <path>
  _pa_file="$1"; _pa_role="$2"; _pa_path="$3"
  _pa_rows="$(role_patterns "$_pa_file" "$_pa_role")"
  [ -n "$_pa_rows" ] || return 1
  while IFS= read -r _pa_pat || [ -n "${_pa_pat:-}" ]; do
    [ -n "${_pa_pat:-}" ] || continue
    _pa_re="$(glob_to_regex "$_pa_pat")"
    if printf '%s\n' "$_pa_path" | grep -qE "^${_pa_re}$"; then
      return 0
    fi
  done <<EOF
$_pa_rows
EOF
  return 1
}

verdict_file_default() { # <state-dir>
  printf '%s/verdicts.tsv' "${1:-.opencode-exec}"
}

# role_verdict_ok <ticket> <verdict-file>: 0 when an audit-confirmed
# test-bug verdict exists for the ticket.
role_verdict_ok() {
  _vv_ticket="${1:-}"
  _vv_log="${2:-}"
  [ -n "$_vv_ticket" ] || return 1
  [ -f "$_vv_log" ] || return 1
  awk -F'\t' -v t="$_vv_ticket" '
    NR==1 && $1=="ts_epoch" { next }
    $2==t && $3=="test-bug" && $4!="" && $4!="-" { found=1 }
    END { exit !found }
  ' "$_vv_log"
}

# role_scope_offenders <file> <role> <ticket> <verdict-file>: read paths on
# stdin, print the offending paths. For designer/tester a missing or invalid
# config fails closed: every path is printed plus a marker line.
role_scope_offenders() {
  _so_file="${1:-}"; _so_role="${2:-}"; _so_ticket="${3:-}"; _so_verdicts="${4:-}"
  _so_missing=0
  case "$_so_role" in
    designer|tester) role_scope_config_ok "$_so_file" || _so_missing=1 ;;
  esac
  while IFS= read -r _so_path || [ -n "${_so_path:-}" ]; do
    [ -n "${_so_path:-}" ] || continue
    if [ "$_so_missing" = "1" ]; then
      printf '%s\n' "$_so_path"
      continue
    fi
    case "$_so_role" in
      designer|tester)
        role_path_allowed "$_so_file" "$_so_role" "$_so_path" || printf '%s\n' "$_so_path"
        ;;
      build)
        if role_path_allowed "$_so_file" build_forbidden "$_so_path"; then
          if ! role_verdict_ok "$_so_ticket" "$_so_verdicts"; then
            printf '%s\n' "$_so_path"
          fi
        fi
        ;;
      *) printf '%s\n' "$_so_path" ;;
    esac
  done
  if [ "$_so_missing" = "1" ]; then
    printf 'missing-or-invalid-.opencode-scope.json\n'
  fi
  return 0
}
