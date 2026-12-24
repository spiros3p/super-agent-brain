#!/bin/sh
# role-scope.sh - mechanical diff-scope gate for builder/designer/tester PRs.
# Sourced by pr-create.sh, pr-merge.sh, and check-pr-provenance.sh.
#
# Role identity is derived from the dispatch lane / stamped in the PR footer
# ("- Role: <role>"). This library turns that identity into a path check
# against the committed repo config .opencode-scope.json read from the BASE
# ref (never the PR head, so a PR cannot weaken its own gate):
#   {
#     "designer":       ["design/**"],
#     "tester":         ["tests/**", "e2e/**", "playwright.config.*"],
#     "build_forbidden":["tests/**", "e2e/**", "playwright.config.*"]
#   }
#   * designer: may only touch designer paths; code/HTML extensions are denied
#               even under design/** (zero code/HTML).
#   * tester:   may only touch tester paths (test config/fixtures/snapshots).
#   * build:    may not touch build_forbidden paths unless the ticket has an
#               audit-confirmed test-bug verdict for that path.
# Every role FAILS CLOSED when .opencode-scope.json is missing or invalid.
# A config with an empty build_forbidden list grants build unrestricted scope
# ONLY when it explicitly declares "platform": true (template repo exception).
# .opencode-scope.json itself is forbidden in every PR diff, except the
# narrow audit-time bootstrap exemption (no base config; diff adds it).
#
# Verdict ledger: <state>/verdicts.tsv with tab-separated columns
#   ts_epoch | ticket | verdict | audit_ref | path | note
# A build PR is cleared to touch one build_forbidden path only when a row
# exists for the ticket with verdict=test-bug, a non-empty note, a matching
# path glob, and an audit_ref matching an audits/research dispatch row for
# the same ticket in <state>/dispatch-log.tsv. scripts/record-verdict.sh is
# the writer for this ledger.
#
# Glob syntax: "*" any run without "/", "**" any run including "/", "?" one
# character. Patterns match the full repo-relative path.
#
# Config path: callers pass an explicit file. Tests may override with
# ROLE_SCOPE_CONFIG; product callers use the target repo's base-ref config.

role_scope_test_overrides_ok() { # env overrides honored only in the offline test harness
  [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ]
}

role_state_dir() { # <default>: OPENCODE_EXEC_STATE only under test overrides, else default
  if role_scope_test_overrides_ok && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then
    printf '%s' "$OPENCODE_EXEC_STATE"
  else
    printf '%s' "$1"
  fi
}

footer_has_duplicates() { # stdin=PR body: 0 when a Builder/Role/Ticket/Reviewer line repeats
  awk '
    /^## Agents & models/ { infooter=1; next }
    infooter && /^## / { exit }
    infooter && /^- (Builder|Role|Ticket|Reviewer):/ { n[$2]++ }
    END { for (k in n) if (n[k] > 1) exit 0; exit 1 }
  '
}

# Shared PR API helpers (single definitions; pr-merge.sh,
# check-pr-provenance.sh and pr-create.sh source this library).
# GH_AGENT_BIN must be set by the caller before invoking these.

pr_files_of() { # <repo> <pr>: changed paths (filename + previous_filename for renames/copies), one per line
  # per_page=100 + --paginate fetches ALL pages (API caps at 3000 files).
  # Newline/CR inside a path is refused BEFORE newline-splitting: jq errors
  # (non-zero exit) instead of emitting a split-ambiguous list; callers fail
  # closed on that error.
  "$GH_AGENT_BIN" api "repos/$1/pulls/$2/files?per_page=100" --paginate --jq '.[] | .filename, (.previous_filename // empty) | if test("\n|\r") then error("newline-or-cr-in-path") else . end'
}
pr_head_sha_of() { # <repo> <pr>: head commit SHA (race guard for --match-head-commit)
  "$GH_AGENT_BIN" api "repos/$1/pulls/$2" --jq .head.sha
}
pr_base_oid_of() { # <repo> <pr>: base commit SHA (config pinned to reviewed base)
  "$GH_AGENT_BIN" pr view "$2" --repo "$1" --json baseRefOid --jq .baseRefOid
}
pr_tree_of() { # <repo> <sha>: "<mode> <path>" per head-tree entry (recursive)
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --paginate --jq '.tree[] | if (.path | test("\n|\r")) then error("newline-or-cr-in-tree-path") else "\(.mode) \(.path)" end'
}
pr_tree_truncated() { # <repo> <sha>: prints "true"/"false" (fail closed when true/unfetchable for dsh)
  "$GH_AGENT_BIN" api "repos/$1/git/trees/$2?recursive=1" --jq .truncated
}
footer_value_of() { # <label>: print the "- <label>: <value>" line inside the "## Agents & models" section
  awk -v label="$1" '
    /^## Agents & models/ { infooter=1; next }
    infooter && /^## / { exit }
    infooter && index($0, "- " label ":") == 1 {
      sub("^- " label ":[[:space:]]*", "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }
  ' || true
}

role_name_ok() { # <role>
  case "${1:-}" in
    build|designer|tester) return 0 ;;
    *) return 1 ;;
  esac
}

role_lane_to_role() { # <lane>: designer*/tester* map to their editing role; else build
  case "${1:-}" in
    designer|designer-*) printf 'designer\n' ;;
    tester|tester-*) printf 'tester\n' ;;
    *) printf 'build\n' ;;
  esac
}

role_lane_matches() { # <lane> <role>: 0 when the lane belongs to the role
  case "${2:-}" in
    designer) case "${1:-}" in designer|designer-*) return 0 ;; esac ;;
    tester) case "${1:-}" in tester|tester-*) return 0 ;; esac ;;
    build) case "${1:-}" in build|build-fallback) return 0 ;; esac ;;
  esac
  return 1
}

log_has_ticket_row() { # <log> <ticket>: 0 when log has any dispatch row for ticket
  _lht_log="${1:-}"; _lht_ticket="${2:-}"
  [ -f "$_lht_log" ] && [ -n "$_lht_ticket" ] || return 1
  awk -F'\t' -v t="$_lht_ticket" '
    NR==1 && $1=="ts_epoch" { next }
    $7==t { found=1 }
    END { exit !found }
  ' "$_lht_log"
}

log_latest_role_lane_ok() { # <log> <ticket> <role>: 0 when the most recent builder-lane
  # (build/designer/tester) dispatch for the ticket belongs to <role>. Review/audit
  # rows after it (pipeline order) do not change the builder identity.
  _llr_log="${1:-}"; _llr_ticket="${2:-}"; _llr_role="${3:-}"
  [ -f "$_llr_log" ] && [ -n "$_llr_ticket" ] || return 1
  case "$_llr_role" in build|designer|tester) ;; *) return 1 ;; esac
  awk -F'\t' -v t="$_llr_ticket" -v r="$_llr_role" '
    NR==1 && $1=="ts_epoch" { next }
    {
      if ($7 != t) next
      if ($3 ~ /^designer(-|$)/) last="designer"
      else if ($3 ~ /^tester(-|$)/) last="tester"
      else if ($3=="build" || $3=="build-fallback") last="build"
    }
    END { exit !(last==r) }
  ' "$_llr_log"
}

log_has_role_lane() { # <log> <ticket> <role>: 0 when log has a lane dispatch for the role+ticket
  _lhr_log="${1:-}"; _lhr_ticket="${2:-}"; _lhr_role="${3:-}"
  [ -f "$_lhr_log" ] && [ -n "$_lhr_ticket" ] || return 1
  case "$_lhr_role" in build|designer|tester) ;; *) return 1 ;; esac
  awk -F'\t' -v t="$_lhr_ticket" -v r="$_lhr_role" '
    NR==1 && $1=="ts_epoch" { next }
    $7 != t { next }
    (r=="designer" && $3 ~ /^designer(-|$)/) ||
    (r=="tester" && $3 ~ /^tester(-|$)/) ||
    (r=="build" && ($3=="build" || $3=="build-fallback")) { found=1 }
    END { exit !found }
  ' "$_lhr_log"
}

# role_scope_config_ok <file>: 0 when valid JSON object with at least one
# recognized role list and every item a safe non-empty one-line string.
# Empty/absent build_forbidden requires "platform": true (template only).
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
platform = data.get("platform", False)
if not isinstance(platform, bool):
    raise SystemExit(1)
bf = data.get("build_forbidden")
if not isinstance(bf, list) or len(bf) == 0:
    if platform is not True:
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
  # "**/" matches zero or more directories; trailing "/**" handled by @@DOUBLE@@.
  printf '%s' "$1" \
    | sed -e 's/[][\\.^$+(){}|]/\\&/g' \
          -e 's~\*\*/~@@DS@@~g' \
          -e 's/\*\*/@@DOUBLE@@/g' \
          -e 's/\*/[^\/]*/g' \
          -e 's/?/./g' \
          -e 's/@@DOUBLE@@/.*/g' \
          -e 's~@@DS@@~(.*/)?~g'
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

role_designer_path_denied() { # <path>: 0 when NOT an allowlisted designer asset/token/doc type.
  # Allowlist (not denylist): extensionless files and code/markup/template
  # types (incl. .svg, which can carry script) are denied.
  _rdp_base="$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')"
  _rdp_base="${_rdp_base##*/}"
  case "$_rdp_base" in
    *.*) ;;
    *) return 0 ;;
  esac
  case "${_rdp_base##*.}" in
    md|txt|json|yaml|yml|toml|csv|png|jpg|jpeg|gif|webp|avif|ico|pdf|woff|woff2|ttf|otf|mp4|webm)
      return 1 ;;
  esac
  return 0
}

tree_entry_mode() { # <tree-lines> <path>: exact entry mode; else an ancestor
  # symlink/gitlink mode (120000/160000); else empty. Shell string compares
  # only - never awk -v, whose escape processing would mangle backslash paths.
  _tem_tree="$1"; _tem_path="$2"; _tem_exact=""; _tem_anc=""
  printf '%s\n' "$_tem_tree" | while IFS= read -r _tem_line || [ -n "${_tem_line:-}" ]; do
    _tem_mode="${_tem_line%% *}"
    _tem_p="${_tem_line#* }"
    if [ "$_tem_p" = "$_tem_path" ]; then
      printf '%s\n' "$_tem_mode"
      return 0
    fi
    case "$_tem_path" in
      "$_tem_p"/*)
        case "$_tem_mode" in 120000|160000) printf '%s\n' "$_tem_mode"; return 0 ;; esac
        ;;
    esac
  done
  return 0
}

verdict_file_default() { # <state-dir>
  printf '%s/verdicts.tsv' "${1:-.opencode-exec}"
}

role_audit_ref_ok() { # <ticket> <audit_ref> <dispatch-log>: 0 when audit row matches
  _var_ticket="${1:-}"; _var_ref="${2:-}"; _var_log="${3:-}"
  [ -n "$_var_ticket" ] && [ -n "$_var_ref" ] && [ -f "$_var_log" ] || return 1
  awk -F'\t' -v t="$_var_ticket" -v r="$_var_ref" '
    NR==1 && $1=="ts_epoch" { next }
    ($3=="audits" || $3=="audits-fallback" || $3=="research" || $3=="research-fallback") && $7==t && ($1==r || $2==r) { found=1 }
    END { exit !found }
  ' "$_var_log"
}

# role_verdict_ok <ticket> <verdict-file> <path>: 0 when a valid
# audit-confirmed test-bug verdict row clears this exact path glob.
role_verdict_ok() {
  _vv_ticket="${1:-}"; _vv_file="${2:-}"; _vv_path="${3:-}"
  [ -n "$_vv_ticket" ] && [ -n "$_vv_path" ] && [ -f "$_vv_file" ] || return 1
  _vv_log="$(dirname "$_vv_file")/dispatch-log.tsv"
  _vv_tab="$(printf '\t')"
  while IFS="$_vv_tab" read -r _vv_ts _vv_t _vv_verdict _vv_ref _vv_vpath _vv_note || [ -n "${_vv_ts:-}" ]; do
    [ "${_vv_ts:-}" = "ts_epoch" ] && continue
    [ "${_vv_t:-}" = "$_vv_ticket" ] || continue
    [ "${_vv_verdict:-}" = "test-bug" ] || continue
    [ -n "${_vv_ref:-}" ] && [ "$_vv_ref" != "-" ] || continue
    [ -n "${_vv_vpath:-}" ] && [ "$_vv_vpath" != "-" ] || continue
    [ -n "${_vv_note:-}" ] || continue
    [ -n "${_vv_log:-}" ] && [ -f "$_vv_log" ] || continue
    role_audit_ref_ok "$_vv_ticket" "$_vv_ref" "$_vv_log" || continue
    _vv_re="$(glob_to_regex "$_vv_vpath")"
    if printf '%s\n' "$_vv_path" | grep -qE "^${_vv_re}$"; then
      return 0
    fi
  done <"$_vv_file"
  return 1
}

# role_scope_offenders <file> <role> <ticket> <verdict-file>: read paths on
# stdin, print the offending paths. Missing/invalid config fails closed for
# every role: every path is printed plus a marker line.
role_scope_offenders() {
  _so_file="${1:-}"; _so_role="${2:-}"; _so_ticket="${3:-}"; _so_verdicts="${4:-}"
  _so_cfg_ok=1
  role_scope_config_ok "$_so_file" || _so_cfg_ok=0
  while IFS= read -r _so_path || [ -n "${_so_path:-}" ]; do
    [ -n "${_so_path:-}" ] || continue
    if [ "$_so_cfg_ok" = "0" ]; then
      printf '%s\n' "$_so_path"
      continue
    fi
    if [ "$_so_path" = ".opencode-scope.json" ]; then
      printf '%s\n' "$_so_path"
      continue
    fi
    case "$_so_role" in
      designer)
        if role_path_allowed "$_so_file" designer "$_so_path" && ! role_designer_path_denied "$_so_path"; then
          :
        else
          printf '%s\n' "$_so_path"
        fi
        ;;
      tester)
        role_path_allowed "$_so_file" tester "$_so_path" || printf '%s\n' "$_so_path"
        ;;
      build)
        if role_path_allowed "$_so_file" build_forbidden "$_so_path"; then
          if ! role_verdict_ok "$_so_ticket" "$_so_verdicts" "$_so_path"; then
            printf '%s\n' "$_so_path"
          fi
        fi
        ;;
      *) printf '%s\n' "$_so_path" ;;
    esac
  done
  if [ "$_so_cfg_ok" = "0" ]; then
    printf 'missing-or-invalid-.opencode-scope.json\n'
  fi
  return 0
}

zfile_has_cr_or_lf() { # <file>: 0 when raw -z output contains any CR/LF byte.
  # Raw -z output is NUL-terminated per path, so any CR/LF byte is inside a
  # path (catches trailing-newline names that post-tr counting misses).
  [ "$(tr -cd '\n\r' <"$1" | wc -c | tr -d ' ')" -gt 0 ]
}

# old_paths_from_name_status_z: read NUL-separated `git diff --name-status -z`
# on stdin and print old paths of renames/copies, one per line. Exits 1 on
# malformed input or CR/newline in a path (callers fail closed).
old_paths_from_name_status_z() {
  python3 -c 'import sys
data = sys.stdin.buffer.read().split(b"\0")
out = []
i = 0
while i < len(data):
    st = data[i]; i += 1
    if st == b"":
        break
    code = st[:1]
    if code in (b"R", b"C"):
        if i + 1 >= len(data):
            sys.exit(1)
        p = data[i]; i += 2
    else:
        if i >= len(data):
            sys.exit(1)
        i += 1
        continue
    if b"\n" in p or b"\r" in p:
        sys.exit(1)
    out.append(p)
sys.stdout.buffer.write(b"\n".join(out) + (b"\n" if out else b""))'
}

# role_config_from_api <gh-bin> <repo> <base> <out>: fetch the BASE-ref
# .opencode-scope.json (never the PR head) decoded to <out>; 1 on failure.
role_config_from_api() {
  _rca_b64="$("$1" api "repos/$2/contents/.opencode-scope.json?ref=$3" --jq .content 2>/dev/null)" || return 1
  [ -n "$_rca_b64" ] || return 1
  printf '%s' "$_rca_b64" | python3 -c 'import sys, base64; sys.stdout.buffer.write(base64.b64decode(sys.stdin.read()))' >"$4" 2>/dev/null || return 1
  [ -s "$4" ]
}

# role_config_fetch_status <gh-bin> <repo> <base> <out>: print ok|404|error.
# Only an explicit HTTP 404 counts as "no config"; anything else is an error.
role_config_fetch_status() {
  _rcfs_err="$(mktemp)" || { printf 'error\n'; return 0; }
  if _rcfs_b64="$("$1" api "repos/$2/contents/.opencode-scope.json?ref=$3" --jq .content 2>"$_rcfs_err")"; then
    rm -f "$_rcfs_err"
    if [ -n "$_rcfs_b64" ] && printf '%s' "$_rcfs_b64" | python3 -c 'import sys, base64; sys.stdout.buffer.write(base64.b64decode(sys.stdin.read()))' >"$4" 2>/dev/null && [ -s "$4" ]; then
      printf 'ok\n'
    else
      printf 'error\n'
    fi
    return 0
  fi
  if grep -qE 'HTTP 404|404 Not Found|"status":404' "$_rcfs_err" 2>/dev/null; then
    rm -f "$_rcfs_err"
    printf '404\n'
    return 0
  fi
  rm -f "$_rcfs_err"
  printf 'error\n'
}

# git_old_paths <base> <head>: print old paths for renames/copies; fail closed.
git_old_paths() {
  _gop_tmp="$(mktemp)" || return 1
  if ! git diff --name-status -z "$1" "$2" >"$_gop_tmp" 2>/dev/null; then
    rm -f "$_gop_tmp"
    return 1
  fi
  if ! _gop_out="$(old_paths_from_name_status_z <"$_gop_tmp")"; then
    rm -f "$_gop_tmp"
    return 1
  fi
  rm -f "$_gop_tmp"
  printf '%s' "$_gop_out"
}
