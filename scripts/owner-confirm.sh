#!/usr/bin/env bash
# shellcheck shell=bash
# owner-confirm.sh - verified owner-confirmation library (audit-p0 G5,
# P0-7/S6), sourced by opencode-exec.sh.
# Sourced only: function definitions, no exec side effects.
#
# owner_confirm_verified <reference> <expected-owner/repo> <ticket> <brief-sha256> <head-sha>  (ADR-017)
#   Exit 0 iff ALL of (a)(b)(c) hold; refused (nonzero, fail-closed)
#   otherwise. Callers die 64 on refusal.
#   <head-sha> is the dispatch dir's local HEAD (git rev-parse HEAD)
#   at verify time (exec: pre-attach, pre-fetch); the phrase below
#   binds it, so an approval granted against a different tip refuses
#   (stale). Orchestrators derive it identically before commenting:
#   git -C <dispatch-dir> rev-parse HEAD.
#   Canonical brief hash: <brief-sha256> is the sha256 of the brief text
#   with ALL trailing newlines stripped, computed as
#   printf '%s' of the TASK argv joined with spaces with trailing '\n'
#   characters removed BEFORE any sync preamble / lane header / footer
#   mutation (local: TASK at exec parse; queued pump dispatches: the
#   brief-file-derived argv string at exec parse -- hash that same
#   string). Orchestrators derive it from a brief file as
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
#         one is given; an empty expected repo (remote-less dispatch
#         dir: no derivable origin) waives the match for full comment
#         URLs only — callers refuse shorthand there (ADR-017).
#         Anything else (free text) prints 'unverified format' and
#         returns nonzero WITHOUT any network/gh call.
#     (b) The configured owner authored the fetched object: the JSON
#         response's .user.login equals OWNER_CONFIRM_USER resolved
#         via conf-lib.sh conf_value_local (gitignored
#         scripts/workspace.local.conf first, tracked
#         scripts/workspace.conf fallback; exact, case-sensitive)
#         -- an existing issue/comment alone is
#         NOT approval, and an agent/bot-posted comment never satisfies
#         this unless its author login is the configured owner. Unset/
#         empty OWNER_CONFIRM_USER refuses before any gh call.
#     (c) The object's text (.body when it is a non-empty string, else
#         .title when it is a string, else ""; body null/missing/
#         empty-string counts as absent and falls back to title; a
#         present non-empty body always wins) contains the EXACT
#         approval-phrase substring binding ticket + brief hash + head:
#         SABO-APPROVE ticket=<ticket> brief-sha256=<hex> head=<40hex>
#         (BREAKING since ADR-017: head-less phrases refuse. <ticket>
#         kebab shape, <hex> ^[0-9a-f]{64}$, and head ^[0-9a-f]{40}$ are
#         validated before any gh call; any mismatch refuses.)
#   JSON is parsed with jq when present, else python3; missing both, or
#   an unparseable response, refuses fail-closed. A well-formed reference
#   whose lookup fails prints 'cannot verify' and returns nonzero (404
#   is 'cannot verify ... not found'). gh transport/API failure is also
#   'cannot verify'. Fail-closed throughout.
#   Binary resolution: $OWNER_CONFIRM_GH_BIN (test seam), else
#   $GH_AGENT_BIN, else gh-agent.sh beside this file (the pr-gate.sh
#   pattern). Env seams are honored ONLY under ROLE_SCOPE_ALLOW_TESTS=1
#   (conf-lib test_hook_allowed, sonnet-audit-2 P2-1); production
#   ignores them and uses the sibling gh-agent.sh. GH_AGENT_ENV (the
#   token-file location gh-agent.sh reads) is operator configuration,
#   deliberately NOT gated -- the bot-identity check below bounds its
#   abuse for approvals. Identity check: after binary + approver
#   resolution and BEFORE fetching the approval object, the verifying
#   agent's login (`gh api user --jq .login` via the resolved binary)
#   must resolve and must differ from OWNER_CONFIRM_USER (distinct
#   bot); empty/nonzero/equal all refuse fail-closed, for every
#   reference form. Never prints a token; the reference itself (a
#   public URL/id) may be echoed in errors.

_OWNER_CONFIRM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_OWNER_CONFIRM_ROOT="$(cd "$_OWNER_CONFIRM_DIR/.." && pwd)"
# conf_value lives in conf-lib.sh beside this file; callers source it
# first, but a standalone source (unit tests) may not have -- pull it in
# when absent so the OWNER_CONFIRM_USER read below always resolves.
if ! command -v conf_value >/dev/null 2>&1 && [ -f "$_OWNER_CONFIRM_DIR/conf-lib.sh" ]; then
  # shellcheck source=conf-lib.sh
  . "$_OWNER_CONFIRM_DIR/conf-lib.sh"
fi

owner_confirm_verified() { # <reference> <expected-owner/repo> <ticket> <brief-sha256> <head-sha>
  local _ref="${1:-}" _expected="${2:-}" _ticket="${3:-}" _hash="${4:-}" _head="${5:-}"
  local _o="" _r="" _n="" _cid="" _path="" _bin="" _out="" _rc=0
  local _owner_user="" _conf="" _login="" _body="" _parse_rc=0 _phrase=""
  local _bot_login="" _bot_rc=0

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
  # (callers enforce the same shape), a lowercase 64-hex brief hash,
  # and a lowercase 40-hex head (ADR-017).
  if ! [[ "$_ticket" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] \
      || ! [[ "$_hash" =~ ^[0-9a-f]{64}$ ]] \
      || ! [[ "$_head" =~ ^[0-9a-f]{40}$ ]]; then
    echo "owner-confirm: cannot verify '$_ref': invalid ticket, brief-sha256, or head shape (want kebab ticket, ^[0-9a-f]{64}$, ^[0-9a-f]{40}$); refusing" >&2
    return 1
  fi

  # Configured owner gate (before any gh call): commented-form
  # OWNER_CONFIRM_USER resolved local-first (workspace.local.conf,
  # else tracked workspace.conf) under the platform ROOT (lib-root
  # fallback when ROOT is unset, e.g. standalone unit sourcing).
  _conf="${ROOT:-$_OWNER_CONFIRM_ROOT}/scripts/workspace.conf"
  if command -v conf_value_local >/dev/null 2>&1; then
    _owner_user="$(conf_value_local "$_conf" OWNER_CONFIRM_USER)"
  fi
  if [ -z "$_owner_user" ]; then
    echo "owner-confirm: OWNER_CONFIRM_USER not configured in scripts/workspace.local.conf or scripts/workspace.conf; refusing (set via init --owner-confirm-user <login>)" >&2
    return 1
  fi

  # Gated env seams (P2-1): honored only under ROLE_SCOPE_ALLOW_TESTS=1
  # (conf-lib test_hook_allowed); production falls straight to the
  # sibling gh-agent.sh, never to a neighboring env candidate.
  _bin="$_OWNER_CONFIRM_DIR/gh-agent.sh"
  if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
    _bin="${OWNER_CONFIRM_GH_BIN:-${GH_AGENT_BIN:-$_bin}}"
  fi

  # Bot-identity check (P2-1, before any approval fetch): the
  # verifying agent must be a distinct bot from the approver.
  _bot_login="$("$_bin" api user --jq .login 2>/dev/null)" || _bot_rc=$?
  _bot_login="$(printf '%s' "$_bot_login" | head -n 1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  if [ "$_bot_rc" -ne 0 ] || [ -z "$_bot_login" ]; then
    echo "owner-confirm: cannot verify '$_ref': cannot verify verifying agent identity (gh api user failed or empty login); refusing" >&2
    return 1
  fi
  if [ "$_bot_login" = "$_owner_user" ]; then
    echo "owner-confirm: cannot verify '$_ref': verifying agent login '$_bot_login' equals approver OWNER_CONFIRM_USER -- approvals must be verified by a distinct bot identity (configure the gh-agent.env bot token); refusing" >&2
    return 1
  fi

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

  _phrase="SABO-APPROVE ticket=${_ticket} brief-sha256=${_hash} head=${_head}"
  case "$_body" in
    *"$_phrase"*) ;;
    *)
      echo "owner-confirm: cannot verify '$_ref': missing required approval phrase for ticket $_ticket (want SABO-APPROVE ticket=<ticket> brief-sha256=<brief-sha256> head=<head> in the configured owner's comment)" >&2
      return 1 ;;
  esac
  return 0
}

# Consumption ledger (ADR-017): one approval authorizes exactly one
# dispatch. The key is the canonical GitHub API path of the approved
# OBJECT — comment-URL form keys repos/<o>/<r>/issues/comments/<cid>,
# shorthand keys repos/<o>/<r>/issues/<n>: different objects, different
# keys, consumption is per-key.
owner_confirm_key() { # <reference>: print canonical API-path key; rc1 bad format (no network)
  local _ref="${1:-}" _o="" _r=""
  if [[ "$_ref" =~ ^https://github\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(issues|pull)/([1-9][0-9]*)#issuecomment-([1-9][0-9]*)$ ]]; then
    printf 'repos/%s/%s/issues/comments/%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[5]}"
    return 0
  elif [[ "$_ref" =~ ^([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)#([1-9][0-9]*)$ ]]; then
    printf 'repos/%s/%s/issues/%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
    return 0
  fi
  return 1
}

owner_confirm_consumed() { # <ledger-file> <key>: rc0 when key already consumed
  local _ledger="${1:-}" _key="${2:-}"
  [ -n "$_key" ] && [ -f "$_ledger" ] || return 1
  awk -F'\t' -v k="$_key" 'NR==1 && $1=="ts_epoch" { next } $2==k { found=1 } END { exit !found }' "$_ledger"
}

owner_confirm_consume() { # <ledger-file> <key> <ticket> <brief-sha256> <head> <repo>
  # Locked check+append (atomic): if the key is already present rc1
  # (replay); else appends the row (header first when absent) rc0.
  # Unwritable/missing-flock ledger rc nonzero, fail-closed. The lock
  # is the repo ledger flock (<ledger-dir>/dispatch-log.lock via
  # ledger-lib ledger_lock_acquire when sourced, else an equivalent
  # flock held on the same path) — check and append both happen under it.
  local _ledger="${1:-}" _key="${2:-}" _ticket="${3:-}" _hash="${4:-}" _head="${5:-}" _repo="${6:-}"
  local _dir _rc=0 _own_lock=0
  [ -n "$_ledger" ] && [ -n "$_key" ] || return 1
  _dir="$(dirname "$_ledger")"
  mkdir -p "$_dir" 2>/dev/null || return 1
  chmod 700 "$_dir" 2>/dev/null || true
  if command -v ledger_lock_acquire >/dev/null 2>&1; then
    ledger_lock_acquire "$_ledger" || return 1
  else
    command -v flock >/dev/null 2>&1 || return 1
    exec {OWNER_CONFIRM_LOCK_FD}>"$_dir/dispatch-log.lock" || return 1
    flock "$OWNER_CONFIRM_LOCK_FD" || { exec {OWNER_CONFIRM_LOCK_FD}>&-; return 1; }
    _own_lock=1
  fi
  if owner_confirm_consumed "$_ledger" "$_key"; then
    _rc=1
  else
    if [ ! -f "$_ledger" ]; then
      printf 'ts_epoch\tkey\tticket\tbrief_sha256\thead\trepo\n' >>"$_ledger" 2>/dev/null || _rc=1
    fi
    if [ "$_rc" -eq 0 ]; then
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$_key" "$_ticket" "$_hash" "$_head" "$_repo" >>"$_ledger" 2>/dev/null || _rc=1
    fi
  fi
  if [ "$_own_lock" -eq 1 ]; then
    exec {OWNER_CONFIRM_LOCK_FD}>&-
  else
    ledger_lock_release
  fi
  return "$_rc"
}
