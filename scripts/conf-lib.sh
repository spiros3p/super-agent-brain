#!/bin/sh
# shellcheck shell=sh
# Shared workspace.conf readers (commented-form keys), sourced by executor
# scripts. Sourcing must stay side-effect free: function definitions only.

test_hook_allowed() { # rc0 iff ROLE_SCOPE_ALLOW_TESTS == 1 (exact)
  # Central gate for env hooks (sonnet-audit-2 P2-1, S4): the env vars
  # OWNER_CONFIRM_GH_BIN, GH_AGENT_BIN, GH_BIN, GH_AGENT and
  # TOKEN_SCOPE_GH_BIN are honored ONLY under this flag; production
  # ignores them entirely and resolution falls straight to the sibling
  # gh-agent.sh default (never to a neighboring env candidate).
  # Internal assignments by scripts themselves (resolved vars, not env
  # input) are unaffected. GH_AGENT_ENV is deliberately NOT gated: it
  # is operator configuration (token-file location), and the
  # owner-confirm bot-identity check bounds its abuse for approvals.
  [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ]
}

conf_value() { # <file> <key>: last non-empty commented "# KEY=value", trimmed; empty if absent
  # First '=' splits key/value: values (shell commands) may contain
  # spaces and further '=' chars, preserved verbatim after the first '='.
  [ -r "$1" ] || return 0
  awk -v k="$2" '
    $0 ~ "^[[:space:]]*#[[:space:]]*" k "=" {
      v = substr($0, index($0, "=") + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v != "") last = v
    }
    END { if (last != "") print last }
  ' "$1" 2>/dev/null
}

conf_value_local() { # <workspace.conf-path> <key>: local sibling wins, else tracked
  # Precedence: <dir-of-tracked>/workspace.local.conf (gitignored, 0600,
  # init-written) first — same commented-form parser, last non-empty
  # wins within the file — falling back to the tracked file when the
  # local value is empty/absent. Scope in phase 1: OWNER_CONFIRM_USER
  # (approver identity is per-installation, never shipped); the
  # mechanism itself is generic for any key.
  _cvl_v="$(conf_value "$(dirname -- "$1")/workspace.local.conf" "$2")"
  if [ -z "$_cvl_v" ]; then
    _cvl_v="$(conf_value "$1" "$2")"
  fi
  printf '%s' "$_cvl_v"
}

conf_slug_of() { # <path|name>: basename uppercased, non-alnum -> '_'; empty input -> empty
  [ -n "$1" ] || return 0
  _cs_v="$(basename -- "$1" 2>/dev/null || printf '%s' "$1")"
  printf '%s' "$_cs_v" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_'
  printf '\n'
}

repo_slug_of() { # <dir>: unified repo slug — git-common-dir parent basename (linked worktree resolves to its main repo), else toplevel basename, else dir basename; empty input -> empty
  [ -n "$1" ] || return 0
  _rs_common="$(git -C "$1" rev-parse --git-common-dir 2>/dev/null)" || _rs_common=""
  _rs_v=""
  if [ -n "$_rs_common" ]; then
    case "$_rs_common" in
      /*) ;;
      *) _rs_common="$1/$_rs_common" ;;
    esac
    _rs_v="$(basename -- "$(dirname -- "$_rs_common")")"
  fi
  if [ -z "$_rs_v" ]; then
    _rs_top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || _rs_top=""
    if [ -n "$_rs_top" ]; then
      _rs_v="$(basename -- "$_rs_top")"
    else
      _rs_v="$(basename -- "$1")"
    fi
  fi
  printf '%s\n' "$_rs_v"
}

workspace_slug() { # <root>: WORKSPACE_SLUG from conf, else basename(root)
  _ws_v="$(conf_value "$1/scripts/workspace.conf" WORKSPACE_SLUG)"
  if [ -z "$_ws_v" ]; then
    _ws_v="$(basename "$1")"
  fi
  printf '%s\n' "$_ws_v"
}

custom_providers() { # <root>: ALLOWED_PROVIDERS from conf (commented form)
  conf_value "$1/scripts/workspace.conf" ALLOWED_PROVIDERS
}
