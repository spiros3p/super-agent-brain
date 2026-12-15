#!/bin/sh
# Shared gate for the path-scoped dsh/orchestrator builder record (brain-only PRs).
# Sourced by pr-create.sh, pr-merge.sh, check-pr-provenance.sh. POSIX sh only.
# No top-level code: defining functions must never fail, so sourcing is safe
# under `set -eu` in sh, bash, and dash.
#
# Truthful Builder forms:
#   opencode: "opencode / <agent> / <model>" (executor lane label)
#   dsh:      "dsh / orchestrator / <model>" (trailing text allowed), valid ONLY
#             when every changed path is brain markdown in the allowlist below.
#
# Allowlist (closed):
#   - root *.md EXCEPT INIT.md (human-owned) and TICKETS.md (gitignored ops state,
#     case-insensitive: init.md / TICKETS.MD etc all refused)
#   - DECISIONS/**.md, RUNBOOKS/**.md, HANDOFF/**.md, INCIDENTS/**.md,
#     .agents/skills/**.md (only .md; every other suffix fails closed)
# Everything else (scripts/, opencode/models/*.json, dsh/models/*, any other
# file) fails closed. Matching is on cleaned segments, not string prefixes:
# any leading "/", "//", trailing "/", "/./", "/../", backslash, or "."
# / ".." segment is refused before allowlist matching, so traversal probes
# such as DECISIONS/../scripts/evil.sh never pass.

builder_is_dsh() { # <builder value>: 0 when "dsh / orchestrator / <model>", model non-empty
  _bid="$1"
  case "$_bid" in
    "dsh / orchestrator / "*)
      _bid_rest="${_bid#dsh / orchestrator / }"
      [ -n "$_bid_rest" ] || return 1
      # whitespace-only model is empty: refuse
      _bid_trim="$(printf '%s' "$_bid_rest" | tr -d '[:space:]')"
      [ -n "$_bid_trim" ] || return 1
      case "$_bid_rest" in
        *unknown*|*UNKNOWN*|*"none yet"*|*"None yet"*|*"not recorded"*) return 1 ;;
      esac
      return 0
      ;;
  esac
  return 1
}

builder_ok_opencode() { # <builder value>: lane label "opencode / <agent> / <model>"
  _boo="$1"
  case "$_boo" in
    ""|*"unknown"*|*"UNKNOWN"*|*"none yet"*|*"None yet"*|*"not recorded"*|*"orchestrator"*) return 1 ;;
  esac
  case "$_boo" in
    "opencode / "*)
      _boo_rest="${_boo#opencode / }"
      case "$_boo_rest" in
        *" / "*)
          _boo_agent="${_boo_rest%% / *}"; _boo_model="${_boo_rest#* / }"
          [ -n "$_boo_agent" ] && [ -n "$_boo_model" ] && return 0
          return 1
          ;;
        *) return 1 ;;
      esac
      ;;
    *) return 1 ;;
  esac
}

builder_ok() { # <builder value>: opencode lane label OR dsh orchestrator form
  # (the dsh form additionally needs the path-scope check at the call site)
  builder_is_dsh "$1" && return 0
  builder_ok_opencode "$1"
}

brain_path_allowed() { # <path>: 0 when the path is orchestrator-editable brain markdown
  _bpa="$1"
  case "$_bpa" in
    ""|"."|"..") return 1 ;;
  esac
  # newline/CR in a path is never allowed (fail closed before any splitting).
  _bpa_nl='
'
  _bpa_cr="$(printf '\r')"
  case "$_bpa" in *"$_bpa_nl"*|*"$_bpa_cr"*) return 1 ;; esac
  # absolute paths never allowed
  case "$_bpa" in /*) return 1 ;; esac
  # backslash is never a separator: refuse (defense against alt-separator tricks)
  case "$_bpa" in *\\*) return 1 ;; esac
  # empty segments and dot segments: //, trailing /, leading ./, /./, /.
  case "$_bpa" in *//*|*/|./*|*/./*|*/.) return 1 ;; esac
  # parent segments: ../, /../, trailing /.. (bare ".." handled above)
  case "$_bpa" in ../*|*/../*|*/..) return 1 ;; esac
  # root INIT.md / TICKETS.md refused case-insensitively
  _bpa_lc="$(printf '%s' "$_bpa" | tr 'A-Z' 'a-z')"
  case "$_bpa_lc" in init.md|tickets.md) return 1 ;; esac
  # allowlisted dirs: only .md files pass
  case "$_bpa" in
    DECISIONS/*|RUNBOOKS/*|HANDOFF/*|INCIDENTS/*|.agents/skills/*)
      case "$_bpa" in *.md) return 0 ;; *) return 1 ;; esac
      ;;
  esac
  # root only: any slash left means a non-allowlisted directory
  case "$_bpa" in */*) return 1 ;; esac
  case "$_bpa" in *.md) return 0 ;; esac
  return 1
}

brain_mode_allowed() { # <mode>: 0 when a regular file mode (100644/100755)
  case "$1" in 100644|100755) return 0 ;; *) return 1 ;; esac
}

brain_scope_offenders() { # read paths on stdin, print non-allowlisted ones on stdout
  # Always exits 0 so callers under `set -e` always reach their message print;
  # callers fail closed by testing for non-empty output (and for empty input).
  # CR is refused per line here. A newline inside a path would already have
  # split it into pieces before this function sees it, so callers MUST refuse
  # newline-containing paths BEFORE newline-splitting (NUL-safe git lists with
  # NUL-vs-newline count + jq error guard on API lists); this function is the
  # second layer, not the only one.
  _bso_p=""; _bso_cr="$(printf '\r')"
  while IFS= read -r _bso_p || [ -n "$_bso_p" ]; do
    [ -z "$_bso_p" ] && continue
    case "$_bso_p" in *"$_bso_cr"*) printf '%s\n' "$_bso_p"; continue ;; esac
    brain_path_allowed "$_bso_p" || printf '%s\n' "$_bso_p"
  done
  return 0
}
