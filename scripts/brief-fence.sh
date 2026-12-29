#!/usr/bin/env bash
# Hash-fenced quoting for dispatch briefs (deerflow-port S2, ADR follows
# the trust model in scripts/trust-preamble.txt): quoted project text in
# a brief is wrapped in begin/end marker lines carrying the first 20 hex
# chars of the sha256 of the interior bytes, so interior text cannot
# close (or forge) its own block without carrying its own hash.
#
# Usage:
#   brief-fence.sh <label> <file>        print the fenced block to stdout
#   brief-fence.sh --validate <file>     validate every fence in <file>
#                                        ('-' reads stdin); exit 0 when all
#                                        fences recompute or none are present
# Marker lines (exact): '----- begin <label> <20-hex-token> -----' and
# '----- end <label> <20-hex-token> -----'. Interior bytes run from just
# after the begin line's newline to just before the end line. Failures
# exit 1 naming label+class on stderr (no content echo); usage, missing
# file, and missing sha256sum exit 2 fail-closed. Deterministic, offline.
set -uo pipefail

fail2() { echo "brief-fence: $*" >&2; exit 2; }

command -v sha256sum >/dev/null 2>&1 || fail2 "sha256sum not found; refusing fail-closed"

_token_of() { # <file>: first 20 hex of its sha256
  local _h
  _h="$(sha256sum "$1" | awk '{print $1}')" || return 1
  printf '%s' "${_h:0:20}"
}

_label_ok() { [[ "$1" =~ ^[A-Za-z0-9_-]+$ ]]; }

usage() {
  echo "usage: brief-fence.sh <label> <file> | brief-fence.sh --validate <file|->" >&2
}

if [ "${1:-}" = "--validate" ]; then
  [ "$#" -eq 2 ] || { usage; exit 2; }
  _src="$2"
  if [ "$_src" != "-" ] && [ ! -r "$_src" ]; then
    fail2 "cannot read $_src"
  fi
  _open_label=""; _open_token=""; _interior=""
  _invalid() { echo "brief-fence: invalid fence label=${_open_label:-?} class=$1" >&2; exit 1; }
  _tok_of_str() { # <string>: first 20 hex of its sha256
    local _h
    _h="$(printf '%s' "$1" | sha256sum | awk '{print $1}')" || return 1
    printf '%s' "${_h:0:20}"
  }
  _scan() {
    local _line _kind _rest _label _token _lbl _marker_re _tok1 _tok2 _match
    while IFS= read -r _line || [ -n "$_line" ]; do
      case "$_line" in
        -----' begin '*|-----' end '*)
          if [ "${_line:6:5}" = "begin" ]; then
            _kind="begin"; _rest="${_line:12}"
          else
            _kind="end"; _rest="${_line:10}"
          fi
          _marker_re='^([A-Za-z0-9_-]+) ([0-9a-f]{20}) -----$'
          if ! [[ "$_rest" =~ $_marker_re ]]; then
            _lbl="${_rest%% *}"
            [ -n "$_lbl" ] || _lbl="?"
            echo "brief-fence: invalid fence label=$_lbl class=malformed-marker" >&2
            exit 1
          fi
          _label="${BASH_REMATCH[1]}"; _token="${BASH_REMATCH[2]}"
          if [ "$_kind" = "begin" ]; then
            [ -z "$_open_label" ] || _invalid "nested-begin"
            _open_label="$_label"; _open_token="$_token"
            _interior=""
          else
            [ -n "$_open_label" ] || { echo "brief-fence: invalid fence label=$_label class=end-without-begin" >&2; exit 1; }
            [ "$_label" = "$_open_label" ] || _invalid "label-mismatch"
            [ "$_token" = "$_open_token" ] || _invalid "token-mismatch"
            _tok1="$(_tok_of_str "$_interior")" || fail2 "sha256sum failed on interior"
            _match=0
            [ "$_tok1" = "$_open_token" ] && _match=1
            if [ "$_match" -eq 0 ] && [ -n "$_interior" ]; then
              # Fence mode adds one separator newline when the source
              # file lacks a trailing newline; accept the interior
              # without it too (the token still binds exact bytes).
              _tok2="$(_tok_of_str "${_interior%$'\n'}")" || _tok2=""
              [ "$_tok2" = "$_open_token" ] && _match=1
            fi
            [ "$_match" -eq 1 ] || _invalid "token-mismatch"
            _open_label=""; _open_token=""; _interior=""
          fi
          ;;
        *)
          if [ -n "$_open_label" ]; then
            _interior+="$_line"$'\n'
          fi
          ;;
      esac
    done
  }
  if [ "$_src" = "-" ]; then
    _scan
  else
    _scan <"$_src"
  fi
  if [ -n "$_open_label" ]; then
    _invalid "unclosed-begin"
  fi
  exit 0
fi

# Fence mode: brief-fence.sh <label> <file>
[ "$#" -eq 2 ] || { usage; exit 2; }
_label="$1"; _file="$2"
_label_ok "$_label" || fail2 "invalid label '$_label' (want [A-Za-z0-9_-]+)"
case "$_file" in
  -*) fail2 "invalid file '$_file'" ;;
esac
[ -r "$_file" ] || fail2 "cannot read $_file"
_token="$(_token_of "$_file")" || fail2 "sha256sum failed on $_file"
printf -- '----- begin %s %s -----\n' "$_label" "$_token"
cat "$_file" || fail2 "cannot read $_file"
if [ -s "$_file" ] && [ -n "$(tail -c 1 "$_file" 2>/dev/null)" ]; then
  printf '\n'
fi
printf -- '----- end %s %s -----\n' "$_label" "$_token"
exit 0
