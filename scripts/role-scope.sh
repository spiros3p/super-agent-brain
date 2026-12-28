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
  # shellcheck disable=SC2018,SC2019 # ASCII-only ranges intentional (locale-independent)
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
    if [ -z "${_vv_ref:-}" ] || [ "${_vv_ref:-}" = "-" ]; then continue; fi
    if [ -z "${_vv_vpath:-}" ] || [ "${_vv_vpath:-}" = "-" ]; then continue; fi
    [ -n "${_vv_note:-}" ] || continue
    if [ -z "${_vv_log:-}" ] || [ ! -f "$_vv_log" ]; then continue; fi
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
# Matching runs in ONE python3 process per call: config, verdict ledger and
# dispatch log are read once and every glob compiled once, however many paths
# stdin carries (the previous shell loop spawned python3 twice per path via
# role_scope_config_ok + role_patterns). Stdout/exit-code contract unchanged:
# offenders (plus marker when fail-closed) on stdout, always exit 0. Paths
# arrive on fd 3 because the heredoc occupies stdin as the python program.
role_scope_offenders() {
  _so_file="${1:-}"; _so_role="${2:-}"; _so_ticket="${3:-}"; _so_verdicts="${4:-}"
  _so_rc=0
  python3 - "$_so_file" "$_so_role" "$_so_ticket" "$_so_verdicts" 3<&0 <<'PY' || _so_rc=$?
import json
import os
import re
import sys

_cfg_file, _role, _ticket, _verdict_file = sys.argv[1:5]
_raw = b""
while True:
    _chunk = os.read(3, 65536)
    if not _chunk:
        break
    _raw += _chunk
_paths = [p for p in _raw.decode("utf-8", "surrogateescape").split("\n") if p != ""]


def _glob_regex(pat):
    # Byte-for-byte port of glob_to_regex's sed pipeline (same placeholder
    # order), so compiled patterns decide exactly as the grep -E version did.
    s = re.sub(r"([\\\[\]\.^$+(){}|])", r"\\\1", pat)
    s = s.replace("**/", "@@DS@@")
    s = s.replace("**", "@@DOUBLE@@")
    s = s.replace("*", "[^/]*").replace("?", ".")
    s = s.replace("@@DOUBLE@@", ".*").replace("@@DS@@", "(.*/)?")
    return s


def _compile(pat):
    try:
        return re.compile(_glob_regex(pat))
    except re.error:
        return None


def _matches(compiled, path):
    return any(c is not None and c.fullmatch(path) for c in compiled)


def _config():
    # Port of role_scope_config_ok; returns the parsed config or None.
    try:
        with open(_cfg_file, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None
    found = False
    for r in ("designer", "tester", "build_forbidden"):
        if r not in data:
            continue
        found = True
        items = data[r]
        if not isinstance(items, list):
            return None
        for item in items:
            if not isinstance(item, str) or not item.strip():
                return None
            if any(c in item for c in ("\n", "\r", "\t")):
                return None
    if not found:
        return None
    platform = data.get("platform", False)
    if not isinstance(platform, bool):
        return None
    bf = data.get("build_forbidden")
    if not isinstance(bf, list) or len(bf) == 0:
        if platform is not True:
            return None
    return data


def _patterns(data, key):
    items = data.get(key)
    if not isinstance(items, list):
        return []
    return [i.strip() for i in items if isinstance(i, str) and i.strip()]


_DESIGNER_OK_EXTS = frozenset(
    "md txt json yaml yml toml csv png jpg jpeg gif webp avif ico pdf woff woff2 ttf otf mp4 webm".split()
)


def _designer_denied(path):
    # Port of role_designer_path_denied (ASCII-only lowercasing of basename).
    base = "".join(chr(ord(c) + 32) if "A" <= c <= "Z" else c for c in path.rsplit("/", 1)[-1])
    if "." not in base:
        return True
    return base.rsplit(".", 1)[-1] not in _DESIGNER_OK_EXTS


def _verdict_matchers():
    # Port of role_verdict_ok + role_audit_ref_ok, pre-read once: compiled
    # globs from verdict rows whose audit_ref has an audits/research
    # dispatch row for the ticket in the sibling dispatch-log.tsv.
    if not _ticket or not _verdict_file or not os.path.isfile(_verdict_file):
        return []
    log = os.path.join(os.path.dirname(_verdict_file), "dispatch-log.tsv")
    confirmed = set()
    if os.path.isfile(log):
        with open(log, encoding="utf-8", errors="surrogateescape") as fh:
            for idx, line in enumerate(fh.read().split("\n")):
                f = (line.split("\t") + [""] * 7)[:7]
                if idx == 0 and f[0] == "ts_epoch":
                    continue
                if f[2] in ("audits", "audits-fallback", "research", "research-fallback") and f[6] == _ticket:
                    confirmed.update((f[0], f[1]))
    out = []
    with open(_verdict_file, encoding="utf-8", errors="surrogateescape") as fh:
        for line in fh.read().split("\n"):
            # Shell `read` with IFS-tab collapses tab runs and trims tab ends.
            parts = re.split(r"\t+", line.strip("\t")) if line.strip("\t") else []
            if len(parts) > 6:
                parts = parts[:5] + ["\t".join(parts[5:])]
            f = (parts + [""] * 6)[:6]
            if f[0] == "ts_epoch" or f[1] != _ticket or f[2] != "test-bug":
                continue
            if not f[3] or f[3] == "-" or not f[4] or f[4] == "-" or not f[5]:
                continue
            if f[3] not in confirmed:
                continue
            out.append(_compile(f[4]))
    return out


def _offenders():
    data = _config()
    if data is None:
        return list(_paths), True
    key = {"designer": "designer", "tester": "tester", "build": "build_forbidden"}.get(_role)
    compiled = [_compile(p) for p in _patterns(data, key)] if key else []
    verdicts = None
    bad = []
    for path in _paths:
        if path == ".opencode-scope.json":
            bad.append(path)
        elif _role == "designer":
            if not _matches(compiled, path) or _designer_denied(path):
                bad.append(path)
        elif _role == "tester":
            if not _matches(compiled, path):
                bad.append(path)
        elif _role == "build":
            if _matches(compiled, path):
                if verdicts is None:
                    verdicts = _verdict_matchers()
                if not _matches(verdicts, path):
                    bad.append(path)
        else:
            bad.append(path)
    return bad, False


try:
    _bad, _marker = _offenders()
except Exception:
    _bad, _marker = list(_paths), True
_lines = _bad + (["missing-or-invalid-.opencode-scope.json"] if _marker else [])
if _lines:
    sys.stdout.buffer.write(("\n".join(_lines) + "\n").encode("utf-8", "surrogateescape"))
PY
  if [ "$_so_rc" != "0" ]; then
    # python3 unavailable/unrunnable: stdin is unread, so fail closed here.
    while IFS= read -r _so_path || [ -n "${_so_path:-}" ]; do
      [ -n "${_so_path:-}" ] && printf '%s\n' "$_so_path"
      true
    done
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
