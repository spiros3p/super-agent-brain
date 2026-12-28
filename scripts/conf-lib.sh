#!/bin/sh
# shellcheck shell=sh
# Shared workspace.conf readers (commented-form keys), sourced by executor
# scripts. Sourcing must stay side-effect free: function definitions only.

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

conf_slug_of() { # <path|name>: basename uppercased, non-alnum -> '_'; empty input -> empty
  [ -n "$1" ] || return 0
  _cs_v="$(basename -- "$1" 2>/dev/null || printf '%s' "$1")"
  printf '%s' "$_cs_v" | tr '[:lower:]' '[:upper:]' | tr -c 'A-Z0-9' '_'
  printf '\n'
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
