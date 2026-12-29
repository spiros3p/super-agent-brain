#!/usr/bin/env bash
# shellcheck shell=bash
# owner-confirm.sh - verified owner-confirmation library (audit-p0 G5,
# P0-7/S6), sourced by opencode-exec.sh and remote-opencode-exec.sh.
# Sourced only: function definitions, no exec side effects.
#
# owner_confirm_verified <reference> <expected-owner/repo> <ticket> <brief-sha256>
#   Exit 0 iff ALL of (a)(b)(c) hold; refused (nonzero, fail-closed)
#   otherwise. Callers die 64 on refusal.
#   Canonical brief hash: <brief-sha256> is the sha256 of the brief text
#   with ALL trailing newlines stripped, computed as
#   printf '%s' of the TASK argv joined with spaces with trailing '\n'
#   characters removed BEFORE any sync preamble / lane header / footer
#   mutation (local: TASK at exec parse; queued pump dispatches: the
#   brief-file-derived argv string at exec parse -- hash that same
#   string; remote: the raw --prompt/-- brief text before the lane
#   header is prepended). Orchestrators derive it from a brief file as
#   printf '%s' "$(cat brief-file)" | sha256sum (command substitution
#   strips trailing newlines), so a newline-terminated brief file hashes
#   identically however it reaches the wrapper; the raw file bytes
#   (trailing newline included) are NOT the canonical input.
#     (a) <reference> is an accepted GitHub reference AND the gh API
#         lookup below succeeds (HTTP 200):
#           full comment URL
#           https://github.com/<o>/<r>/issues/<n>#issuecomment-<id>
#           https://github.com/<o>/<r>/pull/<n>#issuecomment-<id>
#           -> GET /repos/<o>/<r>/issues/comments/<id>
#           shorthand <owner>/<repo>#<n>
#           -> GET /repos/<o>/<r>/issues/<n>
#         The <o>/<r> must match the expected <owner/repo> argument when
#         one is given. Anything else (free text) prints 'unverified
#         format' and returns nonzero WITHOUT any network/gh call.
#     (b) The configured owner authored the fetched object: the JSON
#         response's .user.login equals OWNER_CONFIRM_USER from
#         scripts/workspace.conf (commented form, read via conf-lib.sh
#         conf_value from ${ROOT:-<lib-root>}/scripts/workspace.conf;
#         exact, case-sensitive) -- an existing issue/comment alone is
#         NOT approval, and an agent/bot-posted comment never satisfies
#         this unless its author login is the configured owner. Unset/
#         empty OWNER_CONFIRM_USER refuses before any gh call.
#     (c) The object's text (.body when it is a non-empty string, else
#         .title when it is a string, else ""; body null/missing/
#         empty-string counts as absent and falls back to title; a
#         present non-empty body always wins) contains the EXACT
#         approval-phrase substring binding ticket + brief hash:
#         SABO-APPROVE ticket=<ticket> brief-sha256=<hex>
#         (<ticket> kebab shape and <hex> ^[0-9a-f]{64}$ are validated
#         before any gh call; hash/ticket mismatch refuses.)
#   JSON is parsed with jq when present, else python3; missing both, or
#   an unparseable response, refuses fail-closed. A well-formed reference
#   whose lookup fails prints 'cannot verify' and returns nonzero (404
#   is 'cannot verify ... not found'). gh transport/API failure is also
#   'cannot verify'. Fail-closed throughout.
#   Binary resolution: $OWNER_CONFIRM_GH_BIN (test seam), else
#   $GH_AGENT_BIN, else gh-agent.sh beside this file (the pr-gate.sh
#   pattern). Never prints a token; the reference itself (a public
#   URL/id) may be echoed in errors.

_OWNER_CONFIRM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_OWNER_CONFIRM_ROOT="$(cd "$_OWNER_CONFIRM_DIR/.." && pwd)"
# conf_value lives in conf-lib.sh beside this file; callers source it
# first, but a standalone source (unit tests) may not have -- pull it in
# when absent so the OWNER_CONFIRM_USER read below always resolves.
if ! command -v conf_value >/dev/null 2>&1 && [ -f "$_OWNER_CONFIRM_DIR/conf-lib.sh" ]; then
  # shellcheck source=conf-lib.sh
  . "$_OWNER_CONFIRM_DIR/conf-lib.sh"
fi

owner_confirm_verified() { # <reference> <expected-owner/repo> <ticket> <brief-sha256>
  local _ref="${1:-}" _expected="${2:-}" _ticket="${3:-}" _hash="${4:-}"
  local _o="" _r="" _n="" _cid="" _path="" _bin="" _out="" _rc=0
  local _owner_user="" _conf="" _login="" _body="" _parse_rc=0 _phrase=""

  if [[ "$_ref" =~ ^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(issues|pull)/([1-9][0-9]*)#issuecomment-([1-9][0-9]*)$ ]]; then
    _o="${BASH_REMATCH[1]}"; _r="${BASH_REMATCH[2]}"; _n="${BASH_REMATCH[4]}"; _cid="${BASH_REMATCH[5]}"
    _path="repos/$_o/$_r/issues/comments/$_cid"
  elif [[ "$_ref" =~ ^([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)#([1-9][0-9]*)$ ]]; then
    _o="${BASH_REMATCH[1]}"; _r="${BASH_REMATCH[2]}"; _n="${BASH_REMATCH[3]}"
    _path="repos/$_o/$_r/issues/$_n"
  else
    echo "owner-confirm: unverified format for '$_ref': want https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id> (or .../pull/<n>#...) or <owner>/<repo>#<n>" >&2
    return 1
  fi

  if [ -n "$_expected" ] && [ "$_o/$_r" != "$_expected" ]; then
    echo "owner-confirm: cannot verify '$_ref': repository mismatch (want $_expected)" >&2
    return 1
  fi

  # Safe shapes for the binding values before any gh call: ticket kebab
  # (callers enforce the same shape) and a lowercase 64-hex brief hash.
  if ! [[ "$_ticket" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || ! [[ "$_hash" =~ ^[0-9a-f]{64}$ ]]; then
    echo "owner-confirm: cannot verify '$_ref': invalid ticket or brief-sha256 shape (want kebab ticket and ^[0-9a-f]{64}$); refusing" >&2
    return 1
  fi

  # Configured owner gate (before any gh call): commented-form
  # OWNER_CONFIRM_USER in scripts/workspace.conf under the platform
  # ROOT (lib-root fallback when ROOT is unset, e.g. standalone unit
  # sourcing of a copied scripts/ tree).
  _conf="${ROOT:-$_OWNER_CONFIRM_ROOT}/scripts/workspace.conf"
  if command -v conf_value >/dev/null 2>&1; then
    _owner_user="$(conf_value "$_conf" OWNER_CONFIRM_USER)"
  fi
  if [ -z "$_owner_user" ]; then
    echo "owner-confirm: OWNER_CONFIRM_USER not configured in scripts/workspace.conf; refusing" >&2
    return 1
  fi

  _bin="${OWNER_CONFIRM_GH_BIN:-${GH_AGENT_BIN:-$_OWNER_CONFIRM_DIR/gh-agent.sh}}"
  _out="$("$_bin" api "$_path" 2>&1)" || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    case "$_out" in
      *"HTTP 404"*|*"404 Not Found"*|*"Not Found"*)
        echo "owner-confirm: cannot verify '$_ref': not found (GET /$_path)" >&2 ;;
      *)
        echo "owner-confirm: cannot verify '$_ref': gh lookup failed (GET /$_path, exit $_rc)" >&2 ;;
    esac
    return 1
  fi

  # Parse author + text fail-closed: jq when present, else python3
  # (the dispatch-guard.sh lane_get pattern); neither = refuse.
  if command -v jq >/dev/null 2>&1; then
    _login="$(printf '%s' "$_out" | jq -r '(.user.login // "") | if type == "string" then . else "" end' 2>/dev/null)" || _parse_rc=$?
    if [ "$_parse_rc" -eq 0 ]; then
      _body="$(printf '%s' "$_out" | jq -r 'if (.body | type) == "string" and .body != "" then .body elif (.title | type) == "string" then .title else "" end' 2>/dev/null)" || _parse_rc=$?
    fi
  elif command -v python3 >/dev/null 2>&1; then
    _login="$(printf '%s' "$_out" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
u = d.get("user") if isinstance(d, dict) else None
login = u.get("login") if isinstance(u, dict) else None
print(login if isinstance(login, str) else "")
' 2>/dev/null)" || _parse_rc=$?
    if [ "$_parse_rc" -eq 0 ]; then
      _body="$(printf '%s' "$_out" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
b = d.get("body") if isinstance(d, dict) else None
if not isinstance(b, str) or b == "":
    b = d.get("title") if isinstance(d, dict) else None
if not isinstance(b, str):
    b = ""
print(b if isinstance(b, str) else "")
' 2>/dev/null)" || _parse_rc=$?
    fi
  else
    echo "owner-confirm: cannot verify '$_ref': neither jq nor python3 available to parse gh response; refusing" >&2
    return 1
  fi
  if [ "$_parse_rc" -ne 0 ]; then
    echo "owner-confirm: cannot verify '$_ref': unparseable gh response; refusing" >&2
    return 1
  fi

  if [ "$_login" != "$_owner_user" ]; then
    echo "owner-confirm: cannot verify '$_ref': author '$_login' is not the configured owner '$_owner_user'" >&2
    return 1
  fi

  _phrase="SABO-APPROVE ticket=${_ticket} brief-sha256=${_hash}"
  case "$_body" in
    *"$_phrase"*) ;;
    *)
      echo "owner-confirm: cannot verify '$_ref': missing required approval phrase for ticket $_ticket (want SABO-APPROVE ticket=<ticket> brief-sha256=<brief-sha256> in the configured owner's comment)" >&2
      return 1 ;;
  esac
  return 0
}
