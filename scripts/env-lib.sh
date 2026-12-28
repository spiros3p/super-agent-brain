#!/usr/bin/env bash
# env-lib.sh - load_env_file: parse an env file as DATA, never execute it.
# Sourced by caller scripts; defines load_env_file only (sourcing this
# library has no other side effects). Canonical rules (scripts/ticket_lib.py
# mirrors these exactly):
# - Blank lines, lines whose first character is a space/tab (leading-space
#   lines), and comment lines (first character '#') are skipped.
# - One optional leading "export " prefix is stripped (once only).
# - The key (text before the FIRST '=') must match
#   ^[A-Za-z_][A-Za-z0-9_]*$ or loading fails. A line without '=' fails.
# - Split at the FIRST '=' only; later '=' characters stay in the value.
# - One trailing CR is stripped from the line (CRLF files load cleanly).
#   Lines split on LF only: a lone CR inside a line is data, not a
#   separator (mirrored in ticket_lib.py via explicit LF split).
# - File-internal duplicate keys: the LAST occurrence wins (each accepted
#   line overwrites). Environ precedence diverges intentionally from
#   ticket_lib.py: these shell loaders let the FILE win over any
#   pre-existing environment (gh-agent.env must override the harness
#   env), while python _load_file uses setdefault so a pre-existing
#   environ value wins there (pinned by ticket-lib tests).
# - If the value's first and last characters are the same quote character
#   (' or "), exactly one outer quote layer is stripped; an unbalanced
#   quote stays literal. Quoted values keep inner spaces intact.
# - A value containing a command-substitution opener "$(" or a backtick
#   is rejected. A literal dollar alone (e.g. "$100") and braced
#   expansion text (e.g. "${HOME}") PASS through unexpanded: values are
#   data, never expanded, evaluated, or sourced.
# - Each accepted key is exported via: declare -g -- "$key=$value" then
#   export "$key" (key charset already validated; never eval, never source).
# Errors: return 1, stderr names the LINE NUMBER and KEY only (never the
# value). A missing/unreadable file returns 1 naming the file. Callers
# guard with [ -f ... ] when the file is optional and fail closed on rc!=0.

load_env_file() { # <file>
  local _file="${1:-}" _line="" _key="" _value="" _lineno=0 _first="" _last=""
  if [ -z "$_file" ] || [ ! -r "$_file" ]; then
    echo "env-lib: cannot read env file: ${_file:-<missing-argument>}" >&2
    return 1
  fi
  while IFS= read -r _line || [ -n "$_line" ]; do
    _lineno=$((_lineno + 1))
    _line="${_line%$'\r'}"
    case "$_line" in
      ''|' '*|$'\t'*|'#'*) continue ;;
    esac
    case "$_line" in
      'export '*) _line="${_line#export }" ;;
    esac
    case "$_line" in
      *'='*) ;;
      *) echo "env-lib: line $_lineno: missing '=' (no key)" >&2; return 1 ;;
    esac
    _key="${_line%%=*}"
    _value="${_line#*=}"
    if [[ ! "$_key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      echo "env-lib: line $_lineno: invalid key '$_key'" >&2
      return 1
    fi
    case "$_value" in
      *'$('*|*'`'*)
        echo "env-lib: line $_lineno: key $_key: value contains command substitution or backtick" >&2
        return 1 ;;
    esac
    if [ "${#_value}" -ge 2 ]; then
      _first="${_value:0:1}"
      _last="${_value: -1}"
      if { [ "$_first" = "'" ] && [ "$_last" = "'" ]; } || { [ "$_first" = '"' ] && [ "$_last" = '"' ]; }; then
        _value="${_value:1:${#_value}-2}"
      fi
    fi
    declare -g -- "$_key=$_value" || {
      echo "env-lib: line $_lineno: key $_key: cannot set variable" >&2
      return 1
    }
    # shellcheck disable=SC2163 # dynamic name intentional: key charset validated above
    export "$_key" || {
      echo "env-lib: line $_lineno: key $_key: cannot export variable" >&2
      return 1
    }
  done <"$_file"
}
