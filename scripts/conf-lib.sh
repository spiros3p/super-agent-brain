#!/bin/sh
# shellcheck shell=sh
# Shared workspace.conf readers (commented-form keys), sourced by executor
# scripts. Sourcing must stay side-effect free: function definitions only.

conf_value() { # <file> <key>: last non-empty commented "# KEY=value", trimmed; empty if absent
  [ -r "$1" ] || return 0
  awk -F= -v k="$2" '
    $0 ~ "^[[:space:]]*#[[:space:]]*" k "=" {
      v = $2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v != "") last = v
    }
    END { if (last != "") print last }
  ' "$1" 2>/dev/null | tail -n1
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
