#!/usr/bin/env bash
# shellcheck shell=bash
# owner-confirm.sh - verified owner-confirmation library (audit-p0 G5,
# P0-7/S6), sourced by opencode-exec.sh and remote-opencode-exec.sh.
# Sourced only: function definitions, no exec side effects.
#
# owner_confirm_verified <reference> <owner/repo>
#   Exit 0 iff <reference> is an accepted GitHub reference AND the gh API
#   lookup below succeeds (HTTP 200):
#     (a) full comment URL
#         https://github.com/<o>/<r>/issues/<n>#issuecomment-<id>
#         https://github.com/<o>/<r>/pull/<n>#issuecomment-<id>
#         -> GET /repos/<o>/<r>/issues/comments/<id>
#         The <o>/<r> in the URL must match the expected <owner/repo>
#         argument when one is given.
#     (b) shorthand <owner>/<repo>#<n>
#         -> GET /repos/<o>/<r>/issues/<n>
#         Same repo-match rule when an expected repo is given.
#   Anything else (free text) prints 'unverified format' and returns
#   nonzero WITHOUT any network/gh call. A well-formed reference whose
#   lookup fails prints 'cannot verify' and returns nonzero (404 is
#   'cannot verify ... not found'). gh transport/API failure is also
#   'cannot verify'. Fail-closed throughout: callers die 64.
#   Binary resolution: $OWNER_CONFIRM_GH_BIN (test seam), else
#   $GH_AGENT_BIN, else gh-agent.sh beside this file (the pr-gate.sh
#   pattern). Never prints a token; the reference itself (a public
#   URL/id) may be echoed in errors.

_OWNER_CONFIRM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

owner_confirm_verified() { # <reference> <expected-owner/repo>
  local _ref="${1:-}" _expected="${2:-}"
  local _o="" _r="" _n="" _cid="" _path="" _bin="" _out="" _rc=0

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
  return 0
}
