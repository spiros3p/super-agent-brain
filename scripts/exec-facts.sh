#!/usr/bin/env bash
# shellcheck shell=bash
# exec-facts.sh - runtime-facts + transcript-sweep helpers extracted from
# opencode-exec.sh (seam-splits S2). Function bodies verbatim from entry.
# Sourced only by opencode-exec.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: ROOT, STATE_ROOT, STATE, MODEL_STATE, REPO_LOG, TICKET, LANE,
#     MODEL, VARIANT, AGENT (build_runtime_facts lane fallbacks via
#     ${VAR:-unknown}); env OPENCODE_GO_USAGE_URL, QUOTA_SNAPSHOT_FILE,
#     QUOTA_SNAPSHOT_MAX_AGE_SEC.
#   Written: none (stdout only), except sweep_session_transcripts redacts
#     text files in place (temp+mv) under $STATE and
#     $MODEL_STATE/data/opencode/log.
#   FDs touched: none persistent (sweep uses process substitution for find).
#   External commands: tr (endpoint_origin_host); awk, sed, head, sort, date
#     (build_runtime_facts, plus sibling endpoint_origin_host /
#     yaml_value_clean); find, mktemp, dirname, mv, rm, queue_slug
#     (queue-lib.sh) and $ROOT/scripts/secret-registry.sh
#     (sweep_session_transcripts). Builtin printf throughout.

# Sanitized endpoint origin + lowercase host (audit-p0 A4 review): prints
# "<scheme://host[:port]>\t<host>" with userinfo, path, query and fragment
# stripped, so endpoint facts never echo embedded URL credentials or query
# tokens. Host parse: strip userinfo/path/query/fragment, bracketed IPv6,
# lowercase host; a non-numeric port is dropped, never printed.
endpoint_origin_host() {
  local _url="$1" _scheme="" _rest="" _authority="" _hostport="" _host="" _port="" _after="" _disp_host="" _scheme_lc="" _host_lc=""
  case "$_url" in
    *://*) _scheme="${_url%%://*}"; _rest="${_url#*://}" ;;
    *) _rest="$_url" ;;
  esac
  _authority="${_rest%%/*}"
  _authority="${_authority%%\?*}"
  _authority="${_authority%%#*}"
  case "$_authority" in
    *@*) _hostport="${_authority##*@}" ;;
    *) _hostport="$_authority" ;;
  esac
  case "$_hostport" in
    \[*\]*)
      _host="${_hostport#\[}"
      _host="${_host%%\]*}"
      _disp_host="[$_host]"
      _after="${_hostport#*\]}"
      case "$_after" in
        :*) _port="${_after#:}" ;;
      esac
      ;;
    *:*)
      _host="${_hostport%%:*}"
      _port="${_hostport#*:}"
      _disp_host="$_host"
      ;;
    *) _host="$_hostport"; _disp_host="$_hostport" ;;
  esac
  case "$_port" in ''|*[!0-9]*) _port="" ;; esac
  _scheme_lc="$(printf '%s' "$_scheme" | tr '[:upper:]' '[:lower:]')"
  _host_lc="$(printf '%s' "$_host" | tr '[:upper:]' '[:lower:]')"
  _disp_host="$(printf '%s' "$_disp_host" | tr '[:upper:]' '[:lower:]')"
  if [ -n "$_scheme_lc" ]; then
    if [ -n "$_port" ]; then
      printf '%s://%s:%s\t%s\n' "$_scheme_lc" "$_disp_host" "$_port" "$_host_lc"
    else
      printf '%s://%s\t%s\n' "$_scheme_lc" "$_disp_host" "$_host_lc"
    fi
  elif [ -n "$_port" ]; then
    printf '%s:%s\t%s\n' "$_disp_host" "$_port" "$_host_lc"
  else
    printf '%s\t%s\n' "$_disp_host" "$_host_lc"
  fi
}

# YAML scalar cleanup for orchestrator provider/model facts (audit-p0 A4
# review): strip a trailing " #..." comment, trim surrounding whitespace,
# and strip one pair of matching surrounding single/double quotes.
yaml_value_clean() {
  local _v="$1"
  _v="${_v%$'\r'}"
  case "$_v" in
    *" #"*) _v="${_v%% #*}" ;;
  esac
  while case "$_v" in *[[:space:]]) true ;; *) false ;; esac; do
    _v="${_v%[[:space:]]}"
  done
  while case "$_v" in [[:space:]]*) true ;; *) false ;; esac; do
    _v="${_v#[[:space:]]}"
  done
  if [ "${#_v}" -ge 2 ]; then
    case "${_v:0:1}${_v: -1}" in
      '""'|"''") _v="${_v:1:${#_v}-2}" ;;
    esac
  fi
  printf '%s' "$_v"
}

# Runtime-facts block (audit-p0 A4, IDEA-038): local-read snapshot injected
# into the brief at dispatch (after the sync preamble) so executors stop
# guessing ports/state, and appended verbatim to last-run.txt post-run.
# Format (stable keys, one fact per line, deterministic sorted repos):
#   == SABO RUNTIME FACTS (local state, may be stale) ==
#   queue.<repo>.queued=<n> queue.<repo>.running=<n> queue.<repo>.blocked=<n>
#   queue.<repo>.done=<n> queue.<repo>.oldest_age_sec=<sec|->
#   queue.oldest_age_sec=<sec|-> (oldest queued|running across all repos)
#   queue: no queue file | queue: unparsed | queue.repos=0 (header only)
#   quota.max_percent=<n|-> quota.age_sec=<sec|-> quota.stale=true|false
#   quota: no snapshot | quota: unparsed
#   endpoint.usage=<scheme://host[:port]>
#   lane.name=<lane> lane.model=<model> lane.variant=<v|-> lane.agent=<agent>
#   orchestrator.model=<provider/model|unknown>
# Sources (local reads only, no network, no quota-meter call): queue
# $STATE_ROOT/repo-queue.tsv per repo-queue.sh header (repo, ticket, lane,
# task-class, status col5, enqueued_epoch col6, ...; statuses
# queued|running|blocked|done); quota ${QUOTA_SNAPSHOT_FILE:-$STATE_ROOT/
# quota-snapshot.tsv} per quota-meter.sh TSV (col1 ts_epoch, col4 percent),
# stale vs QUOTA_SNAPSHOT_MAX_AGE_SEC (default 3600) as in dispatch-guard.sh;
# endpoint OPENCODE_GO_USAGE_URL (default https://opencode.ai/zen/go/v1/usage);
# lane vars already resolved; orchestrator from dsh/models/orchestrator.yml
# provider/model lines. Advisory only: missing/malformed inputs degrade to
# absent/unparsed lines and never fail dispatch (guard stays enforcement).
build_runtime_facts() {
  local _now _qfile _hdr _lines _repo _nq _nr _nb _nd _oldest _age _global_oldest=""
  _now="$(date +%s 2>/dev/null || printf '0')"
  case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
  printf '%s\n' '== SABO RUNTIME FACTS (local state, may be stale) =='
  _qfile="$STATE_ROOT/repo-queue.tsv"
  if [ ! -r "$_qfile" ]; then
    printf '%s\n' 'queue: no queue file'
  else
    _hdr="$(head -n 1 "$_qfile" 2>/dev/null || true)"
    if [ "$_hdr" != "$(printf 'repo\tticket\tlane\ttask-class\tstatus\tenqueued_epoch\tupdated_epoch\tpid\tpump_starttime')" ]; then
      printf '%s\n' 'queue: unparsed'
    else
      _lines="$(awk -F'\t' '
        NR == 1 { next }
        NF >= 6 && $1 != "" && ($5 == "queued" || $5 == "running" || $5 == "blocked" || $5 == "done") {
          r = $1; gsub(/[^A-Za-z0-9_.-]/, "_", r)
          seen[r] = 1
          if ($5 == "queued") q[r]++
          else if ($5 == "running") u[r]++
          else if ($5 == "blocked") b[r]++
          else d[r]++
          if (($5 == "queued" || $5 == "running") && $6 ~ /^[0-9]+$/) {
            if (!(r in old) || $6 + 0 < old[r]) old[r] = $6 + 0
          }
        }
        END { for (r in seen) printf "%s\t%d\t%d\t%d\t%d\t%d\n", r, q[r] + 0, u[r] + 0, b[r] + 0, d[r] + 0, (r in old) ? old[r] : -1 }
      ' "$_qfile" 2>/dev/null | LC_ALL=C sort 2>/dev/null || true)"
      if [ -z "$_lines" ]; then
        printf '%s\n' 'queue.repos=0' 'queue.oldest_age_sec=-'
      else
        while IFS="$(printf '\t')" read -r _repo _nq _nr _nb _nd _oldest; do
          [ -n "${_repo:-}" ] || continue
          printf 'queue.%s.queued=%s\n' "$_repo" "$_nq"
          printf 'queue.%s.running=%s\n' "$_repo" "$_nr"
          printf 'queue.%s.blocked=%s\n' "$_repo" "$_nb"
          printf 'queue.%s.done=%s\n' "$_repo" "$_nd"
          if [ "${_oldest:-}" != "-1" ] && [ -n "${_oldest:-}" ]; then
            _age=$((_now - _oldest))
            [ "$_age" -lt 0 ] && _age=0
            printf 'queue.%s.oldest_age_sec=%s\n' "$_repo" "$_age"
            if [ -z "$_global_oldest" ] || [ "$_oldest" -lt "$_global_oldest" ]; then
              _global_oldest="$_oldest"
            fi
          else
            printf 'queue.%s.oldest_age_sec=-\n' "$_repo"
          fi
        done <<<"$_lines"
        if [ -n "$_global_oldest" ]; then
          _age=$((_now - _global_oldest))
          [ "$_age" -lt 0 ] && _age=0
          printf 'queue.oldest_age_sec=%s\n' "$_age"
        else
          printf '%s\n' 'queue.oldest_age_sec=-'
        fi
      fi
    fi
  fi
  # Quota snapshot (guard-compatible parse; never calls quota-meter/HTTP).
  local _quota_file _max_age _parsed _ts="" _qmax="" _stale _qage
  _quota_file="${QUOTA_SNAPSHOT_FILE:-$STATE_ROOT/quota-snapshot.tsv}"
  _max_age="${QUOTA_SNAPSHOT_MAX_AGE_SEC:-3600}"
  case "$_max_age" in ''|*[!0-9]*) _max_age=3600 ;; esac
  if [ ! -r "$_quota_file" ]; then
    printf '%s\n' 'quota: no snapshot'
  else
    _parsed="$(awk -F'\t' '
      /^#/ { next }
      $1 == "ts_epoch" { next }
      NF >= 4 {
        if (ts == "" && $1 ~ /^[0-9]+$/) ts = $1
        if ($4 ~ /^[0-9]+(\.[0-9]+)?$/) { v = int($4); if (max == "" || v > max) max = v }
      }
      END { if (ts != "" || max != "") printf "%s %s\n", ts, max }
    ' "$_quota_file" 2>/dev/null || true)"
    { read -r _ts _qmax <<<"$_parsed" || true; }
    case "${_ts:-}" in ''|*[!0-9]*) _ts="" ;; esac
    case "${_qmax:-}" in ''|*[!0-9]*) _qmax="" ;; esac
    if [ -n "$_ts" ] && [ -n "$_qmax" ]; then
      _qage=$((_now - _ts))
      [ "$_qage" -lt 0 ] && _qage=0
      _stale=false
      [ "$_qage" -gt "$_max_age" ] && _stale=true
      printf 'quota.max_percent=%s\n' "$_qmax"
      printf 'quota.age_sec=%s\n' "$_qage"
      printf 'quota.stale=%s\n' "$_stale"
    else
      printf '%s\n' 'quota: unparsed' 'quota.max_percent=-' 'quota.age_sec=-' 'quota.stale=true'
    fi
  fi
  # Endpoint (env or default): display is the sanitized origin only
  # (scheme://host[:port]; userinfo/path/query/fragment stripped).
  local _usage _usage_disp _parts
  _usage="${OPENCODE_GO_USAGE_URL:-https://opencode.ai/zen/go/v1/usage}"
  _parts="$(endpoint_origin_host "$_usage")"
  _usage_disp="${_parts%%$'\t'*}"
  printf 'endpoint.usage=%s\n' "$_usage_disp"
  # Resolved lane + orchestrator model.
  printf 'lane.name=%s\n' "${LANE:-unknown}"
  printf 'lane.model=%s\n' "${MODEL:-unknown}"
  printf 'lane.variant=%s\n' "${VARIANT:--}"
  printf 'lane.agent=%s\n' "${AGENT:-unknown}"
  local _orch="unknown" _prov="" _omodel=""
  if [ -r "$ROOT/dsh/models/orchestrator.yml" ]; then
    _prov="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$ROOT/dsh/models/orchestrator.yml" 2>/dev/null | head -n 1 || true)"
    _omodel="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$ROOT/dsh/models/orchestrator.yml" 2>/dev/null | head -n 1 || true)"
    _prov="$(yaml_value_clean "$_prov")"; _omodel="$(yaml_value_clean "$_omodel")"
    if [ -n "$_prov" ] && [ -n "$_omodel" ]; then
      _orch="$_prov/$_omodel"
    fi
  fi
  printf 'orchestrator.model=%s\n' "$_orch"
  return 0
}

# Post-run transcript sweep (audit-p0 A1, IDEA-063/P1-2): redact text
# artifacts at rest under $STATE (per-(repo,ticket) run dir) in place — transcripts/
# logs (*.txt *.md *.jsonl *.log) NOT sqlite .db files — via
# secret-registry.sh redact --all (a session may echo any ticket's secret)
# through temp+mv per file. Best-effort hygiene layer over the already
# fail-closed evidence surfaces: a per-file failure (nonzero exit OR
# empty output for nonempty input, same detection as secret_redact_all)
# warns loudly on stderr and never changes the dispatch outcome/rc.
# Scans the per-run dir plus, for persistent lanes, the role-dir
# opencode text logs ($MODEL_STATE/data/opencode/log): pre-R3 those logs
# lived under per-run data/ and were swept; post-R3 they live in the
# role dir and must not escape redaction. The role-dir model DB (sqlite,
# R3) lives outside both scanned trees' text set and is not swept
# (sqlite *.db excluded in any case). Smoke: MODEL_STATE==$STATE, so
# the role-log root dedupes away (no double scan of the same tree).
# Called immediately after the executor exits (success or failure), before
# every post-exec restore/exit path below.
sweep_session_transcripts() {
  [ -x "$ROOT/scripts/secret-registry.sh" ] || return 0
  local _state="${STATE:-$STATE_ROOT/runs/$(queue_slug "${REPO_LOG:-platform}")__$TICKET}"
  [ -d "$_state" ] || return 0
  local -a _roots=("$_state")
  local _rolelog="${MODEL_STATE:-}/data/opencode/log"
  if [ -n "${MODEL_STATE:-}" ] && [ "$MODEL_STATE" != "$_state" ] && [ -d "$_rolelog" ]; then
    _roots+=("$_rolelog")
  fi
  local _f _tmp _rc _destdir
  while IFS= read -r -d '' _f; do
    # Same-dir temp: mv onto $_f is then a same-filesystem atomic rename,
    # never a cross-device copy+unlink that truncates $_f if interrupted.
    _destdir="$(dirname "$_f")"
    _tmp="$(mktemp "$_destdir/.redact.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_tmp" ]; then
      echo "opencode-exec: WARN: transcript redaction sweep: cannot create temp file for $_f; dispatch outcome unchanged" >&2
      continue
    fi
    _rc=0
    "$ROOT/scripts/secret-registry.sh" redact --all <"$_f" >"$_tmp" || _rc=$?
    if [ "$_rc" -ne 0 ] || { [ -s "$_f" ] && [ ! -s "$_tmp" ]; }; then
      echo "opencode-exec: WARN: transcript redaction sweep failed for $_f (helper exit $_rc); dispatch outcome unchanged" >&2
      rm -f "$_tmp"
      continue
    fi
    if ! mv "$_tmp" "$_f"; then
      echo "opencode-exec: WARN: transcript redaction sweep: cannot move redacted temp into place for $_f; dispatch outcome unchanged" >&2
      rm -f "$_tmp"
    fi
  done < <(find "${_roots[@]}" -type f \( -name '*.txt' -o -name '*.md' -o -name '*.jsonl' -o -name '*.log' \) -print0 2>/dev/null)
  return 0
}
