#!/usr/bin/env bash
# As-run reviewer model check (deerflow-port S3): records which model
# actually served a review-lane session, from the opencode session DB
# (sqlite at $XDG_DATA_HOME/opencode/opencode.db; review lanes: fresh per-run
# review-sessions/<repo>__<ticket>-<epoch>-<pid>/data/opencode/opencode.db), into a sidecar
# ledger review-model-checks.tsv. A requested model is not an as-run
# model: ok = as-run == configured lane model, mismatch = as-run names
# a different model, unknown = no usable evidence (honest default).
#
# Window rule (persistent sessions accumulate rows across tickets):
# exec captures, pre-spawn, the max anchor value for the session
# (--pre-max below; 0 when unavailable) plus epoch window [start,end]
# around the spawn. Anchor/order column is PRAGMA-detected: `seq` when
# integer-typed (real opencode schema: id is TEXT 'msg_...', seq is the
# integer ordering), else an integer-typed `id` (legacy), else rowid.
# Time slicing prefers an integer time_created-style column when
# present (real schema: epoch ms), else data.time; rows without usable
# time count only via the anchor>pre-max rule when pre-max > 0. The
# latest model-bearing row in-window wins (real sessions interleave
# non-model rows such as outcome records). as_run = "<providerID>/<id>"
# from that row's data.model. Review lanes run on a fresh per-run DB
# since sonnet-audit-2 P2-2 (ephemeral review sessions): --pre-max is
# 0 there, so the window slice covers the whole (fresh) DB.
#
# Modes:
#   check-review-model.sh --pre-max <db> <session-id>
#       Print max session_message id for the session, else 0. Always rc 0.
#   check-review-model.sh --record <db> <session-id> <pre-max>
#       <win-start-epoch> <win-end-epoch> <configured-model>
#       <ticket> <repo> <head-sha> <sidecar-file>
#       Append one sidecar row (ts_epoch ticket repo head_sha
#       configured as_run verdict), verdict ok|mismatch|unknown.
#       Missing python3/DB/table/rows -> unknown row (never crash).
#       Exit 0 when a row was appended, 1 when the sidecar append
#       failed, 2 on usage error.
#   check-review-model.sh --lookup <state-dir> <ticket> <head-sha>
#   check-review-model.sh <state-dir> <ticket> <head-sha>
#       Print "<verdict> <as_run>" of the LATEST sidecar row matching
#       ticket+head; no sidecar/row prints "unknown" with exit 0 so
#       the pr-merge stamp path is uniform (pr-gate.sh reads the same
#       sidecar with its own awk; both are latest-row-wins).
# Sidecar appends go through ledger-lib.sh ledger_append_locked when
# available beside this script (same dir), else a local flock append
# with the same header semantics. Offline; python3 stdlib sqlite3 only.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIDECAR_HEADER='ts_epoch	ticket	repo	head_sha	configured	as_run	verdict'

fail2() { echo "check-review-model: $*" >&2; exit 2; }

usage() {
  echo "usage: check-review-model.sh --pre-max <db> <session-id>" >&2
  echo "       check-review-model.sh --record <db> <session-id> <pre-max> <win-start> <win-end> <configured> <ticket> <repo> <head-sha> <sidecar>" >&2
  echo "       check-review-model.sh [--lookup] <state-dir> <ticket> <head-sha>" >&2
}

# _db_query <db> <session-id> <pre-max> <start-epoch> <end-epoch>
# Prints the as_run "<providerID>/<id>" of the latest in-window row, or
# nothing. Any failure (no python3, no DB, no table, bad schema) prints
# nothing — callers map empty to verdict unknown. Defensively resolves
# column names via PRAGMA so schema drift degrades to unknown, not a crash.
_db_query() {
  local _db="$1" _sid="$2" _premax="$3" _start="$4" _end="$5"
  [ -r "$_db" ] || return 0
  command -v python3 >/dev/null 2>&1 || return 0
  CHECK_REVIEW_MODEL_DB="$_db" CHECK_REVIEW_MODEL_SESSION="$_sid" \
  CHECK_REVIEW_MODEL_PREMAX="$_premax" CHECK_REVIEW_MODEL_START="$_start" \
  CHECK_REVIEW_MODEL_END="$_end" python3 - <<'PY' 2>/dev/null || true
import json, os, sqlite3, sys

db = os.environ["CHECK_REVIEW_MODEL_DB"]
sid = os.environ["CHECK_REVIEW_MODEL_SESSION"]
premax = int(os.environ["CHECK_REVIEW_MODEL_PREMAX"] or 0)
start_ms = int(os.environ["CHECK_REVIEW_MODEL_START"] or 0) * 1000
# Window epochs are inclusive seconds: a row stamped later in the end
# second than end_s.000 still belongs to the run that ended then.
end_ms = int(os.environ["CHECK_REVIEW_MODEL_END"] or 0) * 1000 + 999

def pick(cols, names):
    for n in names:
        if n in cols:
            return n
    return None

def int_col(info, names):
    # info: name -> declared type; first candidate declared INT-ish.
    for n in names:
        if n in info and "INT" in (info[n] or "").upper():
            return n
    return None

def to_ms(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return int(v * 1000) if v < 1e12 else int(v)
    return None

def data_time_ms(data):
    t = data.get("time")
    if isinstance(t, dict):
        t = t.get("created") or t.get("time") or t.get("start")
    return to_ms(t)

try:
    con = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
    info = {r[1]: r[2] for r in con.execute("PRAGMA table_info(session_message)")}
    anchor = int_col(info, ["seq"]) or int_col(info, ["id"]) or "rowid"
    time_col = int_col(info, ["time_created", "time_created_at", "created_at"])
    data_col = pick(info, ["data"])
    sess_col = pick(info, ["session_id", "sessionID", "session"])
    if not data_col:
        sys.exit(0)
    sel = [anchor, data_col]
    if time_col:
        sel.append(time_col)
    q = "SELECT %s FROM session_message" % ", ".join(sel)
    params = []
    if sess_col:
        q += " WHERE %s = ?" % sess_col
        params.append(sid)
    q += " ORDER BY %s DESC" % anchor
    for row in con.execute(q, params):
        try:
            anchor_i = int(row[0])
        except Exception:
            continue
        if anchor_i <= premax:
            break
        try:
            data = json.loads(row[1])
        except Exception:
            continue
        if sess_col is None:
            dsid = data.get("session_id") or data.get("sessionID") or data.get("sessionId")
            if dsid != sid:
                continue
        tms = to_ms(row[2]) if time_col else data_time_ms(data)
        if tms is not None:
            if tms < start_ms or tms > end_ms:
                continue
        elif premax <= 0:
            # No usable timestamp and no anchor captured: cannot slice
            # a persistent session safely -> no evidence.
            continue
        model = data.get("model") or {}
        mid = model.get("id") or ""
        prov = model.get("providerID") or model.get("providerId") or ""
        if mid:
            print(("%s/%s" % (prov, mid)) if prov else mid)
            break
except Exception:
    pass
PY
}

_db_max() { # <db> <session-id>: print max id or 0 (always rc 0)
  local _db="$1" _sid="$2" _out=""
  [ -r "$_db" ] || { printf '0\n'; return 0; }
  command -v python3 >/dev/null 2>&1 || { printf '0\n'; return 0; }
  _out="$(CHECK_REVIEW_MODEL_DB="$_db" CHECK_REVIEW_MODEL_SESSION="$_sid" python3 - <<'PY' 2>/dev/null || true
import os, sqlite3, sys
db = os.environ["CHECK_REVIEW_MODEL_DB"]
sid = os.environ["CHECK_REVIEW_MODEL_SESSION"]
try:
    con = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
    info = {r[1]: r[2] for r in con.execute("PRAGMA table_info(session_message)")}
    def _int_col(names):
        for n in names:
            if n in info and "INT" in (info[n] or "").upper():
                return n
        return None
    anchor = _int_col(["seq"]) or _int_col(["id"]) or "rowid"
    sess_col = next((c for c in ("session_id", "sessionID", "session") if c in info), None)
    if sess_col:
        row = con.execute("SELECT MAX(%s) FROM session_message WHERE %s = ?" % (anchor, sess_col), (sid,)).fetchone()
    else:
        row = con.execute("SELECT MAX(%s) FROM session_message" % anchor).fetchone()
    print(int(row[0]) if row and row[0] is not None else 0)
except Exception:
    print(0)
PY
)"
  case "$_out" in
    ''|*[!0-9-]*) printf '0\n' ;;
    *) printf '%s\n' "$_out" ;;
  esac
}

_sidecar_append() { # <sidecar> <ticket> <repo> <head> <configured> <as_run> <verdict>
  local _file="$1" _ticket="$2" _repo="$3" _head="$4" _conf="$5" _asrun="$6" _verdict="$7"
  if [ -r "$SCRIPT_DIR/ledger-lib.sh" ]; then
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/ledger-lib.sh"
    if ledger_append_locked "$_file" "$SIDECAR_HEADER" \
        "$(date +%s)" "$_ticket" "$_repo" "$_head" "$_conf" "$_asrun" "$_verdict"; then
      return 0
    fi
    return 1
  fi
  local _dir _rc=0
  _dir="$(dirname "$_file")"
  mkdir -p "$_dir" 2>/dev/null || return 1
  chmod 700 "$_dir" 2>/dev/null || true
  (
    flock -x 9 || exit 1
    [ -f "$_file" ] || printf '%s\n' "$SIDECAR_HEADER" >>"$_file" || exit 1
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$_ticket" "$_repo" "$_head" "$_conf" "$_asrun" "$_verdict" >>"$_file" || exit 1
  ) 9>>"$_file.lock" || _rc=1
  return "$_rc"
}

case "${1:-}" in
  --pre-max)
    [ "$#" -eq 3 ] || { usage; exit 2; }
    _db_max "$2" "$3"
    ;;
  --record)
    [ "$#" -eq 11 ] || { usage; exit 2; }
    _rdb="$2"; _rsid="$3"; _rpremax="$4"; _rstart="$5"; _rend="$6"
    _rconf="$7"; _rticket="$8"; _rrepo="$9"; _rhead="${10}"; _rside="${11}"
    case "$_rpremax" in ''|*[!0-9-]*) _rpremax=0 ;; esac
    case "$_rstart" in ''|*[!0-9]*) _rstart=0 ;; esac
    case "$_rend" in ''|*[!0-9]*) _rend=0 ;; esac
    _as_run="$(_db_query "$_rdb" "$_rsid" "$_rpremax" "$_rstart" "$_rend")"
    if [ -n "$_as_run" ] && [ "$_as_run" = "$_rconf" ]; then
      _verdict="ok"
    elif [ -n "$_as_run" ]; then
      _verdict="mismatch"
    else
      _verdict="unknown"
    fi
    if _sidecar_append "$_rside" "$_rticket" "$_rrepo" "$_rhead" "$_rconf" "$_as_run" "$_verdict"; then
      exit 0
    fi
    echo "check-review-model: WARN: cannot append sidecar row to $_rside" >&2
    exit 1
    ;;
  --lookup)
    [ "$#" -eq 4 ] || { usage; exit 2; }
    _ldir="$2"; _lticket="$3"; _lhead="$4"
    _lf="$_ldir/review-model-checks.tsv"
    _lout=""
    if [ -f "$_lf" ]; then
      _lout="$(awk -F'\t' -v t="$_lticket" -v s="$_lhead" '
        NR==1 && $1=="ts_epoch" { next }
        $2==t && $4==s { verdict=$7; asrun=$6 }
        END { if (verdict != "") printf "%s %s", verdict, asrun }
      ' "$_lf")"
    fi
    [ -n "$_lout" ] || _lout="unknown"
    printf '%s\n' "$_lout"
    ;;
  "")
    usage; exit 2
    ;;
  *)
    # Operator form: check-review-model.sh <state-dir> <ticket> <head-sha>
    [ "$#" -eq 3 ] || { usage; exit 2; }
    _ldir="$1"; _lticket="$2"; _lhead="$3"
    _lf="$_ldir/review-model-checks.tsv"
    _lout=""
    if [ -f "$_lf" ]; then
      _lout="$(awk -F'\t' -v t="$_lticket" -v s="$_lhead" '
        NR==1 && $1=="ts_epoch" { next }
        $2==t && $4==s { verdict=$7; asrun=$6 }
        END { if (verdict != "") printf "%s %s", verdict, asrun }
      ' "$_lf")"
    fi
    [ -n "$_lout" ] || _lout="unknown"
    printf '%s\n' "$_lout"
    ;;
esac
exit 0
