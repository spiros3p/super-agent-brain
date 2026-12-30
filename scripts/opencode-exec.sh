#!/usr/bin/env bash
# Launch one opencode executor in a repo main checkout. Keys come from the
# opencode auth file. Per-run evidence state (logs/transcripts/capture/
# last-run/gh) is isolated per (repo,ticket) under
# $STATE_ROOT/runs/<queue_slug(repo)>__<ticket>/ (ticket id alone collides
# when the pump runs the same ticket in two repos concurrently); the
# opencode model DB is split out (local-only-sessions R3, ADR-015):
# non-smoke lanes share a persistent per-(repo x role) XDG trio +
# deterministic session id (ses_<queue_slug(repo)>_<role>, role = lane
# minus -fallback) under $STATE_ROOT/sessions/<queue_slug(repo)>__<role>/,
# so the session continues across tickets; smoke stays ephemeral
# (per-run trio + --title, no --session). Explicit --session-id wins.
# Session storage at rest (audit-p0 A1, IDEA-063/P1-2): both dirs are
# created/chmod 0700 at dispatch (idempotent on existing dirs); after the
# session completes a post-run sweep redacts text transcripts/logs under
# the per-run dir in place (--all, temp+mv per file; the role-dir
# sqlite .db is outside that dir and excluded in any case — see
# secret-registry.sh header KNOWN GAPS).
# pre_exec hook point lives here (see ORCHESTRATOR.md §Lifecycle hooks).
# S2 verdict + outcomes (sonnet-phase1 S2):
# - Review lanes (review|review-fallback, local exec only) tee child
#   stdout+stderr to $STATE_ROOT/runs/<queue_slug(repo)>__<ticket>/review-output.txt (chmod 600); the
#   LAST non-empty line must be exactly
#   `SABO_RESULT status=approved|rejected head=<40hex>` with head = HEAD
#   at completion (pre-restore), else an 'unverified' review-outcomes
#   row with evidence_class (ADR-016) + FAIL.
#   approved+match+rc0 -> outcome 'ok'; rejected+match+rc0 -> 'rejected'
#   (dispatch rc stays 0, WARN printed). Other lanes spawn direct (S1).
# - Per-run outcomes (ALL lanes): one row appended at the FINAL exit
#   point to $STATE_ROOT/dispatch-outcomes.tsv
#   (ts_epoch ts_iso ticket lane repo rc head_sha; repo = dispatch-log
#   col10 derivation). rc is the FINAL wrapper rc: after S1 integrity +
#   marker logic, after the scripted-commit wrapper mapping
#   (_scripted_exit 21/22/23/24 becomes the outcome rc when exec rc==0),
#   and after any restore-failure exit mapping. Head is captured into a
#   var after the scripted-commit block but BEFORE the restore checkout,
#   because the restore moves HEAD to the base branch and would lose the
#   build commit; review heads are likewise captured pre-restore.
set -euo pipefail

# SEARXNG_URL is env-only: unset stays unset (no host-local default baked
# in); hosts with a search service export it in their shell environment.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=dispatch-rules.sh
. "$SCRIPT_DIR/dispatch-rules.sh"
# shellcheck source=owner-confirm.sh
. "$SCRIPT_DIR/owner-confirm.sh"
# shellcheck source=scripted-commit.sh
. "$SCRIPT_DIR/scripted-commit.sh"
# shellcheck source=env-lib.sh
. "$SCRIPT_DIR/env-lib.sh"
# shellcheck source=ledger-lib.sh
. "$SCRIPT_DIR/ledger-lib.sh"
# shellcheck source=queue-lib.sh
. "$SCRIPT_DIR/queue-lib.sh"
AUTH_FILE="${OPENCODE_AUTH_FILE:-${XDG_DATA_HOME:-$HOME/.local/share}/opencode/auth.json}"
STATE_ROOT="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
# Pre-preamble brief byte-length guard (sonnet-phase1 S3): a brief longer
# than this is refused (die 64) before any lock/check touches state,
# instead of failing opaquely downstream. Named constant for tests.
BRIEF_MAX_BYTES=100000
OPENCODE_BIN="${OPENCODE_BIN:-$(command -v opencode || true)}"
[ -n "$OPENCODE_BIN" ] || { echo "opencode-exec: opencode not found in PATH" >&2; exit 4; }

LANE=""
TICKET=""
DIR=""
VARIANT_OVERRIDE=""
SESSION_ID=""
ROLE=""
ROLE_DIR=""
ROLE_SESSION_ID=""
SESSION_CREATED=0
EFFECTIVE_SESSION_ID=""
TITLE=""
ARCHITECT_REASON=""
OWNER_CONFIRMATION=""
BRIEF_SHA256=""
TASK_CLASS="unknown"
AUTO=1
PREFLIGHT="${OPENCODE_EXEC_PREFLIGHT:-0}"

usage() {
  cat <<EOF
usage: $(basename "$0") --lane <lane> --ticket <short> --dir <main-dir> [options] -- "<task>"

required:
  --lane <name>           lane file in opencode/models/ (no .json)
  --ticket <short>        kebab-case ticket; state dir and default title
  --dir <path>            repo main checkout (scripts/workspace.conf), or the
                          platform root for brain tickets (ADR-009: no worktrees)

options:
  --variant <name>        override the lane variant
  --session-id <id>       resume an existing opencode session (wins over
                          the generated per-(repo x role) session id)
  --title <text>          session title (smoke lane only)
  --architect-reason <text> required for --lane architect or any resolved
                          model matching a flagship pattern in
                          routing.json flagship_models (any lane):
                          the build blocker that justifies the flagship lane
  --flagship-reason <text> alias for --architect-reason (same guard)
  --task-class <class>    build|fix|config|vendor|docs|ci|test|research|
                           review|platform|architecture|planning|design|unknown
                           (default: unknown); recorded in last-run and log
  --owner-confirmation <reference> verified GitHub reference authorizing a
                          HIGH-risk brief (scripts/check-brief-risk.sh):
                          https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>
                          (or .../pull/<n>#...) or <owner>/<repo>#<n>; verified
                          via scripts/owner-confirm.sh against the --dir repo:
                          the reference must be authored by the configured
                          OWNER_CONFIRM_USER (scripts/workspace.conf) and
                          contain the exact approval phrase binding ticket +
                          brief sha256 + head (sha256 of the brief text
                          after -- with ALL trailing newlines stripped,
                          printf '%s' "$(cat brief-file)" | sha256sum;
                          head = git -C <main-dir> rev-parse HEAD at
                          dispatch time — derive it the same way before
                          commenting; a moved head stales the approval);
                          one comment authorizes exactly one dispatch
                          (approvals.tsv consumption ledger, ADR-017);
                          remote-less dirs (no derivable origin repo)
                          accept full comment URLs only, shorthand
                          refused; free text refused;
                          required when the brief classifies HIGH, recorded
                          in last-run only
  --no-auto               do not pass --auto (build lanes normally need it)
  --preflight             also run scripts/executor-preflight.sh --dir <main-dir>
                          before dispatch (opt-in; same as
                          OPENCODE_EXEC_PREFLIGHT=1); fail-closed when enabled
  -h, --help

Notes:
  * v2 removed `opencode run --dir`: run from the target directory
    so the session starts there (`cd "$DIR"` runs first).
  * before exec the wrapper fetches origin, requires a clean tree, and
    safe-attaches branch opencode/<ticket> (never -B); fetch failure or a
    dirty tree dies with exit 64. The brief carries the sync mandate plus
    return-to-base as the last step.
  * v2 removed `opencode run --variant`: variant is folded into
    the model string (MODEL#VARIANT joined here; variant override still accepted).
  * --model/--agent overrides are rejected (exit 64); model/agent are
    lane-derived from opencode/models/<lane>.json.
  * build lanes use the build agent; review/planning/decision/audit lanes use
    the read-only plan agent (edit denied built-in, shell denied via injected
    OPENCODE_CONFIG_CONTENT, sensitive env reads denied with shell+grep also
    denied so env contents are unreachable; read/glob/skill/question and
    webfetch/websearch allowed; reviewers navigate via the brief's diff/file
    list + read/glob since grep is denied; post-run HEAD/content-digest
    integrity check fails a plan run that changed the checkout).
  * all lanes spawn with `opencode run --standalone` (private server per
    spawn) so the injected config + stripped env actually reach the model
    process instead of a background service reusing first-start config/env.
  * --auto only approves asks; it never overrides an explicit deny.
  * review lanes must end captured output with exactly
    SABO_RESULT status=approved|rejected head=<40hex> as the LAST
    non-empty line (head = reviewed HEAD at completion, pre-restore);
    every run appends one dispatch-outcomes.tsv row
    (ts_epoch ts_iso ticket lane repo rc head_sha) carrying the FINAL
    wrapper rc (after scripted-commit mapping + restore outcome) and
    the pre-restore head.
  * trust+fence: the wrapper injects scripts/trust-preamble.txt
    verbatim before the sync preamble on every dispatch and validates
    hash-fenced quoting in the original brief pre-exec
    (scripts/brief-fence.sh); a tampered/unclosed fence dies 64,
    no fences present is fine.
  * state: \$OPENCODE_EXEC_STATE or <root>/.opencode-exec/runs/<queue_slug(repo)>__<ticket>/
EOF
}

die() {
  echo "opencode-exec: $*" >&2
  exit 64
}

# Secret-registry redaction (IDEA-047): stdin -> stdout passthrough when the
# tool is absent. Fail closed on helper failure (like the secret lint):
# buffer through temp files and die 64 on helper error, or on empty output
# for non-empty input, instead of writing truncated evidence. Helper
# stderr is NOT masked: redactor errors must surface.
secret_redact_all() {
  if [ -x "$ROOT/scripts/secret-registry.sh" ]; then
    local _in _out _rc=0
    _in="$(mktemp)" || die "secret redaction failed: cannot create temp file"
    _out="$(mktemp)" || { rm -f "$_in"; die "secret redaction failed: cannot create temp file"; }
    cat >"$_in" || { rm -f "$_in" "$_out"; die "secret redaction failed: cannot read input"; }
    "$ROOT/scripts/secret-registry.sh" redact --all <"$_in" >"$_out" || _rc=$?
    if [ "$_rc" -ne 0 ] || { [ -s "$_in" ] && [ ! -s "$_out" ]; }; then
      rm -f "$_in" "$_out"
      die "secret redaction failed (helper exit $_rc); refusing to write evidence unredacted"
    fi
    cat "$_out" || { rm -f "$_in" "$_out"; die "secret redaction failed: cannot write output"; }
    rm -f "$_in" "$_out"
  else
    cat
  fi
}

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

while [ "$#" -gt 0 ]; do
  case "$1" in
    --lane) LANE="${2:?--lane needs a value}"; shift 2 ;;
    --ticket) TICKET="${2:?--ticket needs a value}"; shift 2 ;;
    --dir) DIR="${2:?--dir needs a value}"; shift 2 ;;
    --model) die "refusing --model override (${2:-}): model is lane-derived from opencode/models/\$LANE.json" ;;
    --agent) die "refusing --agent override (${2:-}): agent is lane-derived from opencode/models/\$LANE.json" ;;
    --variant) VARIANT_OVERRIDE="${2:?--variant needs a value}"; shift 2 ;;
    --session-id) SESSION_ID="${2:?--session-id needs a value}"; shift 2 ;;
    --title) TITLE="${2:?--title needs a value}"; shift 2 ;;
    --architect-reason) ARCHITECT_REASON="${2:?--architect-reason needs a value}"; shift 2 ;;
    --flagship-reason) ARCHITECT_REASON="${2:?--flagship-reason needs a value}"; shift 2 ;;
    --task-class) TASK_CLASS="${2:?--task-class needs a value}"; shift 2 ;;
    --owner-confirmation) OWNER_CONFIRMATION="${2:?--owner-confirmation needs a value}"; shift 2 ;;
    --no-auto) AUTO=0; shift ;;
    --preflight) PREFLIGHT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) usage >&2; exit 64 ;;
    *) break ;;
  esac
done
TASK="$*"

[ -n "$LANE" ] || die "--lane is required"
[ -n "$TICKET" ] || die "--ticket is required"
[ -n "$DIR" ] || die "--dir is required"
[ -n "$TASK" ] || die "task is required (use -- before the brief)"
[[ "$TICKET" =~ ^[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*$ ]] || die "ticket must be kebab-case, dots allowed for versions: $TICKET"
# --title is smoke-only: persistent lanes continue via --session (explicit
# --session-id or the generated per-(repo x role) id), never a fresh title.
if [ -n "$TITLE" ] && [ "$LANE" != "smoke" ]; then
  die "--title is smoke-only (persistent lanes use --session)"
fi
_brief_bytes="$(printf '%s' "$TASK" | wc -c)"
_brief_bytes="${_brief_bytes//[[:space:]]/}"
[ "$_brief_bytes" -le "$BRIEF_MAX_BYTES" ] \
  || die "brief too long: $_brief_bytes bytes exceeds BRIEF_MAX_BYTES=$BRIEF_MAX_BYTES (pre-preamble brief byte length); shorten the brief and re-dispatch"
# Canonical brief hash (sonnet-phase1 S4): sha256 of the brief text
# with ALL trailing newlines stripped, exactly as parsed after --,
# BEFORE the sync preamble / runtime-facts / footer mutation below
# (queued pump dispatches: TASK is the brief-file-derived argv string
# at this same parse point -- hash that same stripped string; see
# scripts/owner-confirm.sh header). Computed lazily only when an
# owner confirmation is supplied; sha256sum absent then dies 64.
if [ -n "$OWNER_CONFIRMATION" ]; then
  command -v sha256sum >/dev/null 2>&1 \
    || die "cannot compute brief sha256 (sha256sum missing) for --owner-confirmation ticket $TICKET"
  _h_in="$TASK"
  while [[ $_h_in == *$'\n' ]]; do _h_in="${_h_in::-1}"; done
  BRIEF_SHA256="$(printf '%s' "$_h_in" | sha256sum | awk '{print $1}')"
  unset _h_in
  [[ "$BRIEF_SHA256" =~ ^[0-9a-f]{64}$ ]] \
    || die "cannot compute brief sha256 for --owner-confirmation ticket $TICKET; refusing"
fi

# No global parallel cap (local-only-sessions R2, ADR-015): executors run
# 1-active-per-repo in parallel across repos, bounded by the machine only.
# The per-repo lock below is the only hard gate (plus the queue running
# row); the jobs ledger is record-only evidence, never enforcement.
command -v flock >/dev/null 2>&1 || die "missing flock (util-linux): cannot enforce per-repo lock"
mkdir -p "$STATE_ROOT" || die "cannot create state root $STATE_ROOT"

WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
GH_AGENT_ENV="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"

LANE_FILE="$ROOT/opencode/models/$LANE.json"
[ -f "$LANE_FILE" ] || die "unknown lane: $LANE (missing $LANE_FILE)"

[ -d "$DIR" ] || die "no such directory: $DIR"
REAL_DIR="$("$ROOT/scripts/main-dir.sh" --root "$ROOT" --dir "$DIR")" \
  || die "main-dir check failed for --dir $DIR"
git -C "$REAL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || die "not a git checkout: $REAL_DIR"

# Per-repo hard gate: exclusive flock on a per-repo lock, held for the
# lifetime of the executor. The queue
# (repo-queue.sh) is the waiting room; this lock is the enforcement:
# at most one running executor per repo.
repo_slug() {
  local rel="$1"
  if [ "$rel" = "$ROOT" ]; then
    printf 'platform'
  else
    printf '%s' "${rel#$ROOT/}" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_'
  fi
}
REPO_LOCK_FILE="$STATE_ROOT/repo-$(repo_slug "$REAL_DIR").lock"
exec {REPO_LOCK_FD}>"$REPO_LOCK_FILE" || die "cannot open lock file $REPO_LOCK_FILE"
flock -n "$REPO_LOCK_FD" \
  || die "repo busy: $REPO_LOCK_FILE is held; one executor per repo (queue via repo-queue.sh)"

# Per-(repo,ticket) run state (single source; every $STATE consumer below
# follows): REPO_LOG is the dispatch-log col-10 repo key, derived here
# (before the gh dir) from REAL_DIR. $STATE_ROOT/runs/ is the parent of
# per-run dirs, so a ticket named 'runs' (…__runs) never collides; a
# ticket named 'sessions' needs no reservation either (run state sits
# under runs/, role sessions under sessions/ — no collision).
if [ "$REAL_DIR" = "$ROOT" ]; then
  REPO_LOG="platform"
else
  REPO_LOG="${REAL_DIR#"$ROOT"/}"
fi
STATE="$STATE_ROOT/runs/$(queue_slug "$REPO_LOG")__$TICKET"

# Agent git identity + credentials: commits and pushes are the bot, never the
# owner. Parse the 0600 bot token file as data; use an isolated gh config per
# run. Runs only AFTER the repo lock is held, so a refused (repo-busy)
# launch mutates no run state (this block creates $STATE/gh).
if [ -f "$GH_AGENT_ENV" ]; then
  load_env_file "$GH_AGENT_ENV" || die "cannot parse agent env file $GH_AGENT_ENV as data"
  if [ -n "${GH_TOKEN:-}" ]; then
    export GH_TOKEN
    GH_DIR="$STATE/gh"
    mkdir -p "$GH_DIR"
    chmod 700 "$GH_DIR"
    export GH_CONFIG_DIR="$GH_DIR"
    AGENT_GIT_USER="${AGENT_GIT_NAME:-${WORKSPACE_SLUG}-agent}"
    AGENT_GIT_MAIL="${AGENT_GIT_EMAIL:-${AGENT_GIT_USER}@users.noreply.github.com}"
    export GIT_AUTHOR_NAME="$AGENT_GIT_USER"
    export GIT_AUTHOR_EMAIL="$AGENT_GIT_MAIL"
    export GIT_COMMITTER_NAME="$AGENT_GIT_USER"
    export GIT_COMMITTER_EMAIL="$AGENT_GIT_MAIL"
    export GIT_CONFIG_COUNT=2
    export GIT_CONFIG_KEY_0="credential.helper"
    export GIT_CONFIG_VALUE_0="!gh auth git-credential"
    export GIT_CONFIG_KEY_1="url.https://github.com/.insteadOf"
    export GIT_CONFIG_VALUE_1="git@github.com:"
  fi
fi

AGENT="$(jq -r '.agent // "build"' "$LANE_FILE")"
MODEL="$(jq -r '.model // empty' "$LANE_FILE")"
VARIANT="$(jq -r '.variant // empty' "$LANE_FILE")"

[ -n "$VARIANT_OVERRIDE" ] && VARIANT="$VARIANT_OVERRIDE"

dr_agent_ok "opencode-exec:" exec "$LANE" "$AGENT" || exit 64
dr_model_shape_ok "opencode-exec:" exec "$LANE" "$MODEL" || exit 64
dr_variant_hash_ok "opencode-exec:" "$VARIANT" || exit 64
CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$ROOT")}"
dr_model_provider_ok "opencode-exec:" "$MODEL" "$CUSTOM_PROVIDERS" || exit 64
# Incident 2026-11-19: the flagship/architect model was used for routine
# build, config, research, and review-fix work. Guard the RESOLVED model,
# not just the lane: --lane architect OR any resolved model matching a
# routing.json flagship_models pattern (any lane, incl. planning) needs a
# reason.
# Task-class/lane pairing + flagship guard come from dispatch-rules.sh.
# Incident 2026-11-19: review stays a separate lane/agent, and architect is
# guarded on the RESOLVED model, not just the lane.
# Call order preserves this wrapper's historical check sequence (incl. the
# exec-only Scope: and TSV-safety checks interleaved here).
dr_task_class_ok "opencode-exec:" "$TASK_CLASS" || exit 64
dr_review_lane_ok "opencode-exec:" exec "$LANE" "$TASK_CLASS" || exit 64
case "$LANE" in
  review|review-*)
    # Scoped review (AGENTS.md review protocol): the frozen mandate Scope: line
    # anchors the review; the anchored grep kills empty and mid-sentence passes.
    grep -qE '^Scope: [^[:space:]]+ [^[:space:]]+' <<<"$TASK" \
      || die "refusing review lane without a Scope: line (want an anchored 'Scope: <service> <file>' line carrying the frozen mandate scope)" ;;
esac
dr_review_class_ok "opencode-exec:" "$LANE" "$TASK_CLASS" || exit 64
dr_designer_tester_ok "opencode-exec:" "$LANE" "$TASK_CLASS" || exit 64
dr_reason_cntrl_ok "opencode-exec:" "$ARCHITECT_REASON" || exit 64
dr_tsv_safe_ok "opencode-exec:" "$LANE" "$MODEL" "$VARIANT" || exit 64
NEEDS_REASON="$(dr_needs_reason "$LANE" "$MODEL")"
dr_flagship_class_ok "opencode-exec:" "$NEEDS_REASON" "$TASK_CLASS" || exit 64
dr_reason_presence_ok "opencode-exec:" "$NEEDS_REASON" "$ARCHITECT_REASON" "$LANE" "$MODEL" || exit 64

# Shared dirty-lines helper (Must-fix 1): at the platform root, live
# orchestrator state (ATTENTION.md, RISK-LOG.md) never blocks a dispatch
# and never blocks the post-run branch restore; child repo checks stay
# strict. Both the pre-dispatch gate and the post-run restore check use
# this helper so a dirty ATTENTION.md at the platform root still restores
# the branch after a run. Fail closed (E1): on git status failure this
# returns nonzero with empty output; callers propagate it distinctly
# (pre-exec gate refuses; restore paths treat the tree as dirty/unknown).
# The ATTENTION/RISK-LOG exemption applies only to successful output.
dirty_lines() {
  local _d="${1:-$REAL_DIR}"
  local _out _rc=0
  _out="$(git -C "$_d" status --porcelain 2>/dev/null)" || _rc=$?
  if [ "$_rc" -ne 0 ]; then
    return "$_rc"
  fi
  if [ "$_d" = "$(cd "$ROOT" && pwd -P)" ]; then
    _out="$(printf '%s\n' "$_out" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
  fi
  printf '%s' "$_out"
}

# run_brief_gates: secret/fence/trust + risk lints (globals: TASK TRUST_BLOCK CHECK_SECRETS BRIEF_FENCE CHECK_RISK)
run_brief_gates() {
# Pre-exec gates BEFORE fetch/branch-attach: secret scan, risk gate,
# preflight, and auth check need only the brief/flags, so any refusal here
# leaves the checkout on its start branch (no ticket branch attached yet).
# Secret lint: pipe the brief through check-brief-secrets.sh; fail closed.
# Blocks dispatch on hits or on checker failure; never prints secret values.
CHECK_SECRETS="$ROOT/scripts/check-brief-secrets.sh"
[ -x "$CHECK_SECRETS" ] || die "missing secret checker: $CHECK_SECRETS"
if ! printf '%s' "$TASK" | bash "$CHECK_SECRETS" >/dev/null; then
  die "brief failed secret scan (check-brief-secrets.sh); strip secrets before dispatch"
fi

# Fence lint (deerflow-port S2): validate hash-fenced quoting in the
# ORIGINAL brief beside the secret/risk scans, before any preamble
# injection (BRIEF_SHA256 below stays the hash of the original brief).
# Tampered/unclosed fences refuse dispatch; no fences is fine. The
# validator's stderr names label+class only (no brief content echoed).
BRIEF_FENCE="$ROOT/scripts/brief-fence.sh"
[ -x "$BRIEF_FENCE" ] || die "missing brief fence validator: $BRIEF_FENCE"
_fence_rc=0
_fence_out="$(printf '%s' "$TASK" | bash "$BRIEF_FENCE" --validate - 2>&1)" || _fence_rc=$?
[ "$_fence_rc" -eq 0 ] \
  || die "brief fence validation failed (brief-fence.sh exit $_fence_rc): $_fence_out"
# Trust preamble (S2): single home scripts/trust-preamble.txt, injected
# verbatim before the sync preamble at assembly below (after this
# validation and after BRIEF_SHA256, so the hash is unchanged). Missing
# or unreadable text dies 64 fail-closed on every dispatch.
TRUST_FILE="$ROOT/scripts/trust-preamble.txt"
[ -r "$TRUST_FILE" ] || die "missing trust preamble: $TRUST_FILE"
TRUST_BLOCK="$(cat "$TRUST_FILE"; printf x)" || die "cannot read trust preamble: $TRUST_FILE"
TRUST_BLOCK="${TRUST_BLOCK%x}"

# Risk lint: pipe the brief through check-brief-risk.sh beside the secret
# scan; HIGH requires a verified --owner-confirmation GitHub reference
# (recorded in last-run only).
CHECK_RISK="$ROOT/scripts/check-brief-risk.sh"
[ -x "$CHECK_RISK" ] || die "missing risk checker: $CHECK_RISK"
if [ -n "$OWNER_CONFIRMATION" ] && [[ "$OWNER_CONFIRMATION" == *[[:cntrl:]]* ]]; then
  die "refusing --owner-confirmation with control characters or newline for ticket $TICKET"
fi
return 0
}

run_brief_gates
# Owner/repo from the dispatch dir origin URL (https or ssh form; a
# local-path remote contributes its owner/repo tail). Empty when
# underivable.
dispatch_repo_of() { # <dir>
  local _r=""
  _r="$(git -C "$1" remote get-url origin 2>/dev/null || true)"
  _r="${_r%.git}"
  _r="${_r%/}"
  case "$_r" in
    *://*) _r="${_r#*://*/}" ;;
    *@*:*) _r="${_r#*:}" ;;
  esac
  case "$_r" in
    */*) ;;
    *) printf ''; return 0 ;;
  esac
  case "$_r" in
    /*) _r="$(printf '%s' "$_r" | awk -F/ '{print $(NF-1)"/"$NF}')" ;;
  esac
  if [[ "$_r" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    printf '%s' "$_r"
  fi
}
# run_approval_gates: approval verify + risk classify + preflight (globals: OWNER_CONFIRMATION BRIEF_SHA256 _confirm_head _confirm_key RISK_LEVEL RISK_OUT)
run_approval_gates() {
# Verify-always: a supplied --owner-confirmation (any risk level) must be
# a verified GitHub reference for the dispatch-dir repo before launch;
# free text and unverifiable references die 64 here. ADR-017: the
# approval binds the dispatch-dir HEAD at verify time (pre-attach,
# pre-fetch — local HEAD before any fetch moves refs); the orchestrator
# derives the same head before commenting. Remote-less dirs (no
# derivable origin repo) accept full comment URLs only (expected-repo
# check waived: the URL self-describes its repo, the head binds local
# state); shorthand refs refuse here.
_confirm_head=""; _confirm_repo=""; _confirm_key=""
if [ -n "$OWNER_CONFIRMATION" ]; then
  _confirm_head="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
  [[ "$_confirm_head" =~ ^[0-9a-f]{40}$ ]] \
    || die "cannot bind --owner-confirmation for ticket $TICKET: cannot resolve dispatch-dir HEAD in $REAL_DIR (git rev-parse HEAD); refusing fail-closed"
  _confirm_repo="$(dispatch_repo_of "$REAL_DIR")"
  if [ -z "$_confirm_repo" ]; then
    case "$OWNER_CONFIRMATION" in
      https://github.com/*) ;;
      *) die "refusing shorthand --owner-confirmation for ticket $TICKET: dispatch dir $REAL_DIR has no derivable origin repo (remote-less); a full comment URL is required (ADR-017)" ;;
    esac
    _confirm_expected=""
  else
    _confirm_expected="$_confirm_repo"
  fi
  owner_confirm_verified "$OWNER_CONFIRMATION" "$_confirm_expected" "$TICKET" "$BRIEF_SHA256" "$_confirm_head" \
    || die "refusing unverified --owner-confirmation for ticket $TICKET: want a GitHub reference (https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>, .../pull/<n>#issuecomment-<id>, or <owner>/<repo>#<n> for ${_confirm_expected:-<derived-from-URL>}) whose approved object (the linked comment for comment URLs; the issue body or title for <owner>/<repo>#<n>) is authored by the configured OWNER_CONFIRM_USER and contains SABO-APPROVE ticket=$TICKET brief-sha256=$BRIEF_SHA256 head=$_confirm_head"
  _confirm_key="$(owner_confirm_key "$OWNER_CONFIRMATION")" \
    || die "refusing --owner-confirmation for ticket $TICKET: verified reference yields no approval ledger key (internal mismatch); refusing fail-closed"
fi
RISK_LEVEL=""; RISK_OUT=""; _risk_rc=0
RISK_OUT="$(printf '%s' "$TASK" | bash "$CHECK_RISK")" || _risk_rc=$?
RISK_LEVEL="$(printf '%s\n' "$RISK_OUT" | sed -n 's/^risk:[[:space:]]*\([A-Z][A-Z]*\).*/\1/p' | head -n 1)"
case "$_risk_rc:$RISK_LEVEL" in
  0:LOW|0:MED) ;;
  3:HIGH)
    if [ -z "${OWNER_CONFIRMATION//[[:space:]]/}" ]; then
      die "refusing HIGH-risk brief for ticket $TICKET (risk: HIGH; $RISK_OUT): pass --owner-confirmation '<owner/repo>#<issue>' or 'https://github.com/<owner>/<repo>/issues/<n>#issuecomment-<id>' referencing the approved object (the linked comment for comment URLs; the issue body or title for the <owner>/<repo>#<n> short form) authored by the configured OWNER_CONFIRM_USER containing exactly: SABO-APPROVE ticket=$TICKET brief-sha256=${BRIEF_SHA256:-<sha256-of-canonical-brief>} head=<40hex of git -C $REAL_DIR rev-parse HEAD> before dispatch (free text refused; one approval authorizes one dispatch)"
    fi
    echo "opencode-exec: NOTE: ticket=$TICKET risk=HIGH proceeding with owner confirmation ($RISK_OUT)" >&2 ;;
  *) die "brief risk scan failed (check-brief-risk.sh exit $_risk_rc, level '${RISK_LEVEL:-none}') for ticket $TICKET; refusing fail-closed" ;;
esac

# Executor host preflight (opt-in): --preflight or OPENCODE_EXEC_PREFLIGHT=1.
# Fail-closed when enabled; default off so existing flows are unaffected.
if [ "$PREFLIGHT" = "1" ]; then
  PREFLIGHT_BIN="$ROOT/scripts/executor-preflight.sh"
  [ -x "$PREFLIGHT_BIN" ] || die "missing preflight checker: $PREFLIGHT_BIN"
  bash "$PREFLIGHT_BIN" --dir "$REAL_DIR" \
    || die "executor preflight failed (executor-preflight.sh --dir $REAL_DIR)"
fi

[ -r "$AUTH_FILE" ] || die "cannot read $AUTH_FILE"
return 0
}

run_approval_gates

# sync_and_attach: fetch + base resolution (globals: BRANCH BASE BASE_REF START_BRANCH)
sync_and_attach() {
# Sync + safe-attach (ADR-009): the main checkout is the executor seat.
# Fetch, require a clean tree, then attach branch opencode/<ticket> without
# ever moving it (-B is forbidden): on the right branch proceed; existing
# branch checks out as-is; missing branch is created from the base.
# Fail-closed base (incident 2026-11-24): a stale cached
# refs/remotes/origin/HEAD once cut a run from origin/main while the true
# default was dev (63 commits ahead), staging a 106-file / -62,725-line
# wrong-base diff. Refresh origin/HEAD before trusting it (ignore failure
# when offline), then verify refs/remotes/origin/$BASE exists before attach.
# Base identity uses the fully qualified refs/remotes/origin/$BASE ref so a
# stray local branch named origin/<base> cannot shadow the remote-tracking ref.
BRANCH="opencode/$TICKET"
BASE=""
git -C "$REAL_DIR" remote set-head origin --auto >/dev/null 2>&1 || true
BASE_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if [ -n "$BASE_REF" ]; then
  BASE="${BASE_REF#refs/remotes/origin/}"
elif git -C "$REAL_DIR" rev-parse --verify --quiet refs/remotes/origin/dev >/dev/null; then
  BASE="dev"
else
  BASE="main"
fi
git -C "$REAL_DIR" fetch --prune origin \
  || die "fetch failed in $REAL_DIR; sync before dispatch"
BASE_HEAD_REF="$(git -C "$REAL_DIR" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null || true)"
if ! git -C "$REAL_DIR" rev-parse --verify --quiet "refs/remotes/origin/$BASE" >/dev/null; then
  die "refusing dispatch in $REAL_DIR: base branch origin/$BASE does not exist (origin/HEAD=${BASE_HEAD_REF:-unknown} BASE=$BASE); report the wrong default branch and fix it before dispatch"
fi
return 0
}

sync_and_attach
# Recorded-base guard (incident 2026-11-24): a merge-base ancestry check
# false-refuses a merely-behind branch (base advanced after the cut), then
# lies that the merge-base is not on origin/<base>. Track the base instead:
# the wrapper records it at branch creation
# (git config branch.<name>.opencodeBase). Refuse ONLY on recorded mismatch.
# A merely-behind branch (recorded == current BASE) PASSES. Legacy branches
# with no record refuse once with the record command.
check_branch_base() {
  local _b="$1" _rec=""
  _rec="$(git -C "$REAL_DIR" config --get "branch.${_b}.opencodeBase" 2>/dev/null || true)"
  if [ -n "$_rec" ]; then
    if [ "$_rec" != "$BASE" ]; then
      die "refusing dispatch on wrong-base branch $_b in $REAL_DIR: recorded base $_rec differs from current base $BASE (expected origin/$BASE); merge origin/$BASE into $_b and rerun; the owner must authorize a resume"
    fi
  else
    die "refusing dispatch on branch $_b with no recorded base in $REAL_DIR: confirm the base is $BASE, then record it (git config branch.${_b}.opencodeBase $BASE) and rerun; the owner must authorize a resume"
  fi
}
# Dirty-tree gate: at the platform root, live orchestrator state
# (ATTENTION.md, RISK-LOG.md) never blocks a platform dispatch; child repo
# checks stay strict. A failed git status (E1) refuses fail-closed.
_dirty_rc=0
_dirty_tree="$(dirty_lines "$REAL_DIR")" || _dirty_rc=$?
[ "$_dirty_rc" -eq 0 ] \
  || die "git status failed (exit $_dirty_rc) in $REAL_DIR; refusing to treat tree as clean"
if [ -n "$_dirty_tree" ]; then
  die "refusing dirty tree at $REAL_DIR: commit or stash before dispatch"
fi
CURRENT_BRANCH="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
START_BRANCH="$CURRENT_BRANCH"
BRANCH_CREATED=0
# Post-attach pre-exec failures (redaction/config die) would strand the
# checkout on the ticket branch; the EXIT trap below restores START_BRANCH
# (tree-clean, as post-run restore) and deletes a branch this run created.
restore_on_preexec_fail() {
  trap - EXIT
  local _target="${START_BRANCH:-$BASE}" _dl_rc=0 _dl_out=""
  # E1: a failed git status is dirty/unknown here too: never check out
  # over a tree whose state could not be read.
  _dl_out="$(dirty_lines "$REAL_DIR")" || _dl_rc=$?
  if [ "$_dl_rc" -eq 0 ] && [ -z "$_dl_out" ]; then
    git -C "$REAL_DIR" checkout --quiet "$_target" 2>/dev/null || true
  fi
  if [ "$BRANCH_CREATED" = "1" ]; then
    git -C "$REAL_DIR" branch -D "$BRANCH" >/dev/null 2>&1 || true
  fi
}
# attach_branch: safe-attach + pre-exec trap arms (globals: BRANCH_CREATED START_BRANCH CURRENT_BRANCH)
attach_branch() {
if [ "$CURRENT_BRANCH" = "$BRANCH" ]; then
  check_branch_base "$BRANCH"
  trap restore_on_preexec_fail EXIT
elif git -C "$REAL_DIR" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
  check_branch_base "$BRANCH"
  git -C "$REAL_DIR" checkout "$BRANCH" \
    || die "cannot attach existing branch $BRANCH in $REAL_DIR"
  trap restore_on_preexec_fail EXIT
else
  git -C "$REAL_DIR" checkout -b "$BRANCH" "refs/remotes/origin/$BASE" \
    || die "cannot create branch $BRANCH from origin/$BASE in $REAL_DIR"
  BRANCH_CREATED=1
  trap restore_on_preexec_fail EXIT
  git -C "$REAL_DIR" config "branch.${BRANCH}.opencodeBase" "$BASE" \
    || die "cannot record base $BASE for branch $BRANCH in $REAL_DIR"
fi
return 0
}

attach_branch

# setup_run_state: task assembly + run state + dispatch log row (globals: TASK STATE MODEL_STATE ROLE_DIR EFFECTIVE_SESSION_ID LOG_FILE)
setup_run_state() {
# Brief backstop: the wrapper already synced. The footer is agent-aware:
# build executors leave changes UNCOMMITTED (the wrapper stages/scans/
# commits/pushes post-session via scripted-commit.sh, audit-p0 G7);
# read-only plan agents must not touch the tree. The wrapper restores
# the base branch afterwards in both cases.
RUNTIME_FACTS="$(build_runtime_facts || true)"
# Defense in depth (audit-p0 A4 review): redact the whole facts block
# before it enters the brief, not only on the last-run append path below.
# A redaction failure dies 64 like every secret_redact_all call site (the
# EXIT trap armed at branch-attach restores the start branch).
RUNTIME_FACTS="$(printf '%s\n' "$RUNTIME_FACTS" | secret_redact_all)"
if [ "$AGENT" = "plan" ]; then
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: read-only plan agent — do not edit, commit, or run git commands; wrapper restores base branch.]"
elif [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: leave changes UNCOMMITTED — do not stage, commit, or push; the wrapper stages, credential-scans, commits, and pushes post-session on $BRANCH; if package.json or package-lock.json differ from $BASE, run npm ci before tests; the wrapper restores the checkout to $BASE afterwards; do not stage or commit ATTENTION.md or RISK-LOG.md unless explicitly requested by the task.]"
else
  TASK="$TRUST_BLOCK"$'\n'"[opencode-exec sync: origin fetched; clean tree; on branch $BRANCH (base $BASE).] $RUNTIME_FACTS $TASK [End: leave changes UNCOMMITTED — do not stage, commit, or push; the wrapper stages, credential-scans, commits, and pushes post-session on $BRANCH; if package.json or package-lock.json differ from $BASE, run npm ci before tests; the wrapper restores the checkout to $BASE afterwards.]"
fi

# (Secret scan, risk gate, preflight, and auth check ran pre-attach above.)
# REPO_LOG + STATE were derived before the gh block above (single source);
# the log row below and the persistent session dir/id (R3) reuse REPO_LOG.
mkdir -p "$STATE"
# MODEL_STATE split (R3, ADR-015): smoke keeps the ephemeral per-run
# XDG trio; every other lane uses the persistent role dir (role = lane
# minus -fallback suffix). AUTH_FILE was resolved at the top, before this
# XDG override — only the trio target changes.
if [ "$LANE" = "smoke" ]; then
  MODEL_STATE="$STATE"
else
  ROLE="${LANE%-fallback}"
  ROLE_DIR="$STATE_ROOT/sessions/$(queue_slug "$REPO_LOG")__$ROLE"
  ROLE_SESSION_ID="ses_$(queue_slug "$REPO_LOG")_$ROLE"
  MODEL_STATE="$ROLE_DIR"
fi
# Effective session id (single source for the last-run header, the spawn
# --session arg, and the post-run NOTE): explicit --session-id wins, else
# the generated per-(repo x role) id; empty only for smoke without an
# explicit id (header records '-', spawn uses --title).
if [ -n "$SESSION_ID" ]; then
  EFFECTIVE_SESSION_ID="$SESSION_ID"
elif [ "$LANE" != "smoke" ]; then
  EFFECTIVE_SESSION_ID="$ROLE_SESSION_ID"
fi
mkdir -p "$MODEL_STATE/data/opencode" "$MODEL_STATE/state" "$MODEL_STATE/cache"
# 0700 session storage at rest (audit-p0 A1): tighten the per-run dir,
# the model-state dir (role dir, or per-run dir for smoke), and the
# data/state/cache trio (XDG_* below; data/ holds the opencode session
# DB) on every dispatch — idempotent for existing dirs created loose by
# older runs. (gh dir above is already chmod 700.)
chmod 700 "$STATE" "$MODEL_STATE" "$MODEL_STATE/data" "$MODEL_STATE/state" "$MODEL_STATE/cache"
ln -sfn "$AUTH_FILE" "$MODEL_STATE/data/opencode/auth.json"
# Session-creation marker (R3): read pre-spawn, written post-spawn
# only on the generated-id path (SESSION_ID empty) and only when the
# raw spawn exits rc==0 (write site below, before the NOTE append), so a
# failed spawn never leaves a false marker claiming this run created
# the session, and an explicit --session-id run never touches it (else
# the next generated run would falsely say 'continued'). The post-run
# last-run NOTE reads created vs continued from SESSION_CREATED
# (derived pre-spawn from marker existence); a marker write failure
# warns only, outcome unchanged, and the note still treats the run as
# created.

export XDG_DATA_HOME="$MODEL_STATE/data"
export XDG_STATE_HOME="$MODEL_STATE/state"
export XDG_CACHE_HOME="$MODEL_STATE/cache"
export OPENCODE_DISABLE_AUTOUPDATE=1

TITLE="${TITLE:-$WORKSPACE_SLUG $LANE $TICKET}"

export OPENCODE_LANE="$LANE"
case "$LANE" in
  designer|designer-*) export OPENCODE_ROLE="designer" ;;
  tester|tester-*) export OPENCODE_ROLE="tester" ;;
  *) export OPENCODE_ROLE="build" ;;
esac
export OPENCODE_AGENT="$AGENT"
export OPENCODE_MODEL="$MODEL"
export OPENCODE_VARIANT="${VARIANT:--}"
export OPENCODE_TICKET="$TICKET"
# Orchestrator slug/variant from routing.json (single home; dispatch-rules.sh
# getters return empty on missing/malformed config — no built-in fallback
# defaults; check-model-routing.sh fails closed on bad config).
OPENCODE_ORCHESTRATOR_MODEL="$(dr_routing_orchestrator_model)"
export OPENCODE_ORCHESTRATOR_MODEL
OPENCODE_ORCHESTRATOR_VARIANT="$(dr_routing_orchestrator_variant)"
export OPENCODE_ORCHESTRATOR_VARIANT

printf 'lane=%s agent=%s model=%s variant=%s dir=%s ticket=%s session=%s task_class=%s architect_reason=%s\n' \
  "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$REAL_DIR" "$TICKET" "${EFFECTIVE_SESSION_ID:--}" "$TASK_CLASS" "${ARCHITECT_REASON:--}" \
  | secret_redact_all >"$STATE/last-run.txt"
printf 'risk=%s\n' "$RISK_LEVEL" >>"$STATE/last-run.txt"
if [ -n "$OWNER_CONFIRMATION" ]; then
  printf 'owner_confirmation=%s\n' "$OWNER_CONFIRMATION" | secret_redact_all >>"$STATE/last-run.txt"
  printf 'owner_confirmation_key=%s\n' "$_confirm_key" | secret_redact_all >>"$STATE/last-run.txt"
fi

LOG_FILE="$STATE_ROOT/dispatch-log.tsv"
# Ledger rotation + ticket index (audit-p0 B8, ledger-lib.sh): append
# under the dispatch-log flock; rotate by size BEFORE appending (die
# loud on rotation failure, never append to an oversized ledger);
# index the row best-effort after append (index never gates evidence).
ledger_lock_acquire "$LOG_FILE" || die "cannot lock dispatch ledger $LOG_FILE; refusing dispatch"
if [ ! -f "$LOG_FILE" ]; then
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk\n' >"$LOG_FILE"
fi
ledger_rotate_if_needed "$LOG_FILE" $'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\trepo\tdir\trisk' \
  || die "dispatch ledger rotation failed for $LOG_FILE; refusing to append to oversized unrotated ledger"
TS_EPOCH="$(ledger_close_lock_fds; date +%s)"
TS_ISO="$(ledger_close_lock_fds; date -u +%FT%TZ)"
REASON_LOG="${ARCHITECT_REASON//$'\t'/ }"
# Optional trailing columns (10/11/12): repo slug + main dir + brief risk
# (LOW|MED|HIGH). Readers that join reason from col 9 onward tolerate these;
# dispatch-guard --batch binds its smoke row to col 10 when present
# (legacy 9-col rows: ticket+recency only).
# (REPO_LOG derived before state setup above; reused here, not re-derived.)
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$TS_EPOCH" "$TS_ISO" "$LANE" "$AGENT" "$MODEL" "${VARIANT:--}" "$TICKET" "$TASK_CLASS" "$REASON_LOG" "$REPO_LOG" "$REAL_DIR" "$RISK_LEVEL" \
  | ( ledger_close_lock_fds; secret_redact_all ) >>"$LOG_FILE"
ledger_index_upsert "$LOG_FILE" "$TICKET" "$LANE" "$TS_EPOCH" local
ledger_lock_release
return 0
}

setup_run_state

# build_spawn_args: spawn argv assembly (globals: args TASK)
build_spawn_args() {
if [ -n "$VARIANT" ]; then
  args=(run --standalone --agent "$AGENT" -m "${MODEL}#${VARIANT}")
else
  args=(run --standalone --agent "$AGENT" -m "$MODEL")
fi
[ "$AUTO" = "1" ] && args+=(--auto)
if [ -n "$EFFECTIVE_SESSION_ID" ]; then
  # Explicit --session-id wins over the generated role session (R3); the
  # effective id is the single source computed at state setup.
  args+=(--session "$EFFECTIVE_SESSION_ID")
else
  # Smoke only (validated above): ephemeral per-run session via --title.
  args+=(--title "$TITLE")
fi
args+=("$TASK")
return 0
}

build_spawn_args

cd "$REAL_DIR"
# Plan-lane lockdown (sonnet-phase1 S1): content-aware snapshot after the
# sync preamble/branch-attach (clean tree already enforced pre-attach,
# exempt-aware) and immediately before spawn. The digest covers HEAD, a
# streamed sha256 of `git diff --binary HEAD` (staged+unstaged tracked,
# incl. already-dirty exempt files such as ATTENTION.md), and the sha256
# of every untracked path from `git status --porcelain -z` ?? records
# (NUL-safe: no C-quoting blind spot; rename/copy source records skipped;
# sorted; symlinks hash as `LINK <rel> -> <target>` lines; a path truly
# absent between listing and hashing hashes as a MISSING marker).
# The post-run check recomputes the same digest and fails on any drift --
# a bare porcelain listing cannot see appends to an already-dirty or
# already-untracked file, the content digest can. Wrapper state under
# .opencode-exec postdates this only via the gitignored state dir, which
# porcelain already excludes. Prints the digest; nonzero on any git /
# hash failure (exactly one `status --porcelain -z` call per snapshot).
plan_snapshot_digest() {
  local _d="$1" _head="" _diff_hash="" _out="" _h="" _f="" _rel="" _nentries=0
  local _status_file="" _paths_file="" _sorted_file="" _rec="" _xy="" _path="" _target="" _skip_next=0
  _head="$(git -C "$_d" rev-parse HEAD 2>/dev/null)" || return 1
  _diff_hash="$(git -C "$_d" diff --binary HEAD 2>/dev/null | sha256sum 2>/dev/null)" || return 1
  _diff_hash="${_diff_hash%% *}"
  [ -n "$_diff_hash" ] || return 1
  _status_file="$(mktemp 2>/dev/null)" || return 1
  _paths_file="$(mktemp 2>/dev/null)" || { rm -f "$_status_file"; return 1; }
  _sorted_file="$(mktemp 2>/dev/null)" || { rm -f "$_status_file" "$_paths_file"; return 1; }
  if ! git -C "$_d" status --porcelain -z >"$_status_file" 2>/dev/null; then
    rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1
  fi
  # -z records are NUL-separated `XY <path>` with no C-quoting; a rename/copy
  # record (R/C in XY) is followed by a bare source-path record: skip it.
  # Only ?? paths are collected.
  while IFS= read -r -d '' _rec || [ -n "${_rec:-}" ]; do
    if [ "$_skip_next" -eq 1 ]; then _skip_next=0; continue; fi
    _xy="${_rec:0:2}"
    case "$_xy" in *R*|*C*) _skip_next=1 ;; esac
    if [ "$_xy" = '??' ]; then
      printf '%s\0' "${_rec:3}" >>"$_paths_file" \
        || { rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1; }
    fi
  done <"$_status_file"
  if ! LC_ALL=C sort -z "$_paths_file" >"$_sorted_file" 2>/dev/null; then
    rm -f "$_status_file" "$_paths_file" "$_sorted_file"; return 1
  fi
  rm -f "$_status_file" "$_paths_file"
  while IFS= read -r -d '' _path || [ -n "${_path:-}" ]; do
    [ -n "$_path" ] || continue
    if [ -L "$_d/$_path" ]; then
      _target="$(readlink "$_d/$_path" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
      _out="${_out}LINK ${_path} -> ${_target}"$'\n'
    elif [ -f "$_d/$_path" ]; then
      _h="$(sha256sum "$_d/$_path" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
      _out="${_out}${_path} ${_h%% *}"$'\n'
    elif [ -d "$_d/$_path" ]; then
      _nentries=0
      while IFS= read -r -d '' _f; do
        _rel="${_f#"$_d"/}"
        if [ -L "$_f" ]; then
          _target="$(readlink "$_f" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
          _out="${_out}LINK ${_rel} -> ${_target}"$'\n'
        else
          _h="$(sha256sum "$_f" 2>/dev/null)" || { rm -f "$_sorted_file"; return 1; }
          _out="${_out}${_rel} ${_h%% *}"$'\n'
        fi
        _nentries=$((_nentries + 1))
      done < <(find "$_d/$_path" \( -type f -o -type l \) -print0 2>/dev/null | LC_ALL=C sort -z 2>/dev/null)
      if [ "$_nentries" -eq 0 ]; then
        _out="${_out}${_path} MISSING"$'\n'
      fi
    else
      _out="${_out}${_path} MISSING"$'\n'
    fi
  done <"$_sorted_file"
  rm -f "$_sorted_file"
  printf 'HEAD %s\nDIFF %s\nUNTRACKED\n%s' "$_head" "$_diff_hash" "$_out" \
    | sha256sum 2>/dev/null | awk '{print $1}'
}
# spawn_executor: snapshot/capture/consume/spawn (globals: rc spawn_rc REVIEW_WIN_START REVIEW_WIN_END REVIEW_PRE_MAX SESSION_CREATED)
spawn_executor() {
# Snapshot BEFORE `trap - EXIT` is cleared: a snapshot failure dies here
# (exit 64) while the pre-exec EXIT trap is still armed, so the trap
# restores the start/base branch and deletes a branch this run created --
# the executor is never spawned on an unverifiable tree.
PLAN_PRE_DIGEST=""; PLAN_PRE_OK=0
if [ "$AGENT" = "plan" ]; then
  if PLAN_PRE_DIGEST="$(plan_snapshot_digest "$REAL_DIR")"; then
    PLAN_PRE_OK=1
  fi
  if [ "$PLAN_PRE_OK" -ne 1 ]; then
    die "plan pre-run snapshot failed in $REAL_DIR; refusing to spawn plan executor on an unverifiable tree (branch restored by pre-exec trap)"
  fi
fi
# NOTE: the pre-exec EXIT trap stays armed past this point until the
# approval-consume block below has passed (moved clear site) — consume
# failures die 64 pre-spawn and must restore like other post-attach
# pre-exec failures. Nothing between snapshot and consume dies.
# Token hygiene + permission injection: GH_TOKEN is stripped from the
# model child for ALL lanes (the wrapper process keeps its own GH_TOKEN
# for post-run gh/git); plan spawns only get OPENCODE_CONFIG_CONTENT
# denying shell/edit/grep via "*" plus explicit shell/edit/grep denies,
# allowing read/glob/skill/question/webfetch/websearch, with sensitive
# env reads denied after the read allow (nested read object preserves
# rule order; verified on opencode v2.6.7 `debug agents --standalone`:
# injected rules land last, last-match-wins, *.env.example re-allowed
# after the env denies). With read env-deny + shell deny + grep deny,
# env-file contents are unreachable to a plan model; the tradeoff is
# reviewers navigate by the brief's diff/file list + read/glob instead
# of grep. All spawns pass --standalone (private server per spawn, see
# args above) so this injected config and the stripped env actually
# reach the model process rather than a reused background service.
# Build spawns strip any inherited OPENCODE_CONFIG_CONTENT (no injection).
# S3: every opencode spawn closes REPO_LOCK_FD in the child via
# redirection (the wrapper keeps its own copy and holds the lock for the
# whole run; the model child must not inherit — and so cannot release or
# leak — the lock FD). Capture pipelines close it on the whole
# `( opencode | tee )` subshell, so tee cannot inherit it either
# (an orphaned tee must not wedge the lock).
rc=0
# S2 capture (review lanes only, local exec): tee child output to the
# per-run capture file (0600; the state dir is already 0700) so the
# verdict marker can be machine-parsed post-run. pipefail (set at the
# top of this script) preserves the child rc through the tee pipeline;
# the `|| rc=$?` arm captures it without set -e aborting. Every other
# lane keeps the direct S1 spawn exactly (env -u GH_TOKEN, plan config
# injection unchanged); queue-pump dispatches exec this same wrapper,
# so pump review runs take this same capture+marker path.
REVIEW_CAPTURE_FILE=""
case "$LANE" in
  review|review-fallback) REVIEW_CAPTURE_FILE="$STATE/review-output.txt" ;;
esac
if [ -n "$REVIEW_CAPTURE_FILE" ]; then
  if ! { : >"$REVIEW_CAPTURE_FILE" && chmod 600 "$REVIEW_CAPTURE_FILE"; } 2>/dev/null; then
    echo "opencode-exec: WARN: cannot create/chmod 600 review capture file $REVIEW_CAPTURE_FILE; spawning without capture (verdict marker will classify as missing)" >&2
    REVIEW_CAPTURE_FILE=""
  fi
fi
# Session-creation marker (R3): generated-id path only (SESSION_ID
# empty); explicit --session-id runs never read/write it. Pre-spawn
# only READ the marker to derive SESSION_CREATED: a regular marker file
# means the role session was already created by an earlier generated
# run (continued); anything else is treated as created by this run.
# The marker WRITE happens post-spawn, only on raw spawn rc==0 (see
# below), so a spawn that fails leaves no marker and the next run still
# says created.
if [ "$LANE" != "smoke" ] && [ -z "$SESSION_ID" ]; then
  if [ -f "$ROLE_DIR/session-created" ]; then
    SESSION_CREATED=0
  else
    SESSION_CREATED=1
  fi
fi
# As-run review window (deerflow-port S3): review lanes only. Capture
# the spawn-start epoch and the pre-spawn max session_message id anchor
# for the persistent per-role session DB, so the post-run checker can
# slice this run's rows out of the shared session. Best-effort: any
# gap (no checker/DB/python3) degrades to verdict unknown downstream.
REVIEW_WIN_START=0; REVIEW_WIN_END=0; REVIEW_PRE_MAX=0
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  REVIEW_WIN_START="$(date +%s 2>/dev/null || printf '0')"
  case "$REVIEW_WIN_START" in ''|*[!0-9]*) REVIEW_WIN_START=0 ;; esac
  _review_checker="$ROOT/scripts/check-review-model.sh"
  if [ -x "$_review_checker" ]; then
    REVIEW_PRE_MAX="$(bash "$_review_checker" --pre-max "$MODEL_STATE/data/opencode/opencode.db" "${EFFECTIVE_SESSION_ID:-}" 2>/dev/null || printf '0')"
  fi
  case "$REVIEW_PRE_MAX" in ''|*[!0-9-]*) REVIEW_PRE_MAX=0 ;; esac
fi
# Approval consumption (ADR-017): immediately before spawn, after every
# gate (secret/risk/fence/verify/preflight/snapshot all passed above).
# The key was derived + verified at the pre-exec gate; consume checks
# the ledger under lock (replay race loses here) and appends atomically.
# Any supplied confirmation consumes uniformly, HIGH-required or not.
# Die here restores via the attach EXIT trap; nothing spawns unapproved.
if [ -n "$OWNER_CONFIRMATION" ]; then
  _confirm_ledger="$STATE_ROOT/approvals.tsv"
  if owner_confirm_consumed "$_confirm_ledger" "$_confirm_key"; then
    die "refusing --owner-confirmation replay for ticket $TICKET: approval key $_confirm_key already consumed in $_confirm_ledger; one comment authorizes one dispatch — get a fresh owner comment"
  fi
  owner_confirm_consume "$_confirm_ledger" "$_confirm_key" "$TICKET" "$BRIEF_SHA256" "$_confirm_head" "${_confirm_repo:-}" \
    || die "refusing dispatch for ticket $TICKET: approval consumption failed for key $_confirm_key (ledger $_confirm_ledger; replay race or unwritable ledger) — nothing spawned"
fi
trap - EXIT # exec is about to run; post-run restore below owns the outcome
if [ "$AGENT" = "plan" ]; then
  if [ -n "$REVIEW_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"allow","websearch":"allow","shell":"deny","edit":"deny"}}}}' \
      env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>&1 | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  else
    OPENCODE_CONFIG_CONTENT='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"allow","websearch":"allow","shell":"deny","edit":"deny"}}}}' \
      env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
  fi
elif [ -n "$REVIEW_CAPTURE_FILE" ]; then
  ( env -u GH_TOKEN -u OPENCODE_CONFIG_CONTENT "$OPENCODE_BIN" "${args[@]}" 2>&1 | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
else
  env -u GH_TOKEN -u OPENCODE_CONFIG_CONTENT "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
fi
# Raw spawn rc, captured before plan integrity below may rewrite rc to
# 1: the session-created marker gates on this (spawn succeeded), not on
# the final rc (a plan integrity failure still proves the session ran).
spawn_rc=$rc
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  REVIEW_WIN_END="$(date +%s 2>/dev/null || printf '0')"
  case "$REVIEW_WIN_END" in ''|*[!0-9]*) REVIEW_WIN_END=0 ;; esac
fi
return 0
}

spawn_executor
# Post-run integrity for plan lanes (S1, item 3): before the review
# outcome-row block and the restore flow; a moved HEAD or changed
# content digest (tracked diff and/or pre-existing untracked contents)
# fails the run (nonzero rc, original nonzero preserved), writes no
# outcome row, and never scripted-commits (plan already excluded).
if [ "$AGENT" = "plan" ]; then
  _plan_post_digest=""; _plan_post_ok=0
  if _plan_post_digest="$(plan_snapshot_digest "$REAL_DIR" 2>/dev/null)"; then
    _plan_post_ok=1
  fi
  if [ "$PLAN_PRE_OK" -ne 1 ] || [ "$_plan_post_ok" -ne 1 ] \
     || [ "$_plan_post_digest" != "$PLAN_PRE_DIGEST" ]; then
    echo "opencode-exec: FAIL: plan lane post-run integrity check failed for ticket $TICKET in $REAL_DIR (content digest pre=${PLAN_PRE_DIGEST:-unknown} post=${_plan_post_digest:-unknown}; HEAD/diff/untracked snapshot differs from pre-run); plan runs must not modify the checkout; no review outcome recorded" >&2
    if [ "$rc" -eq 0 ]; then rc=1; fi
  fi
fi
# Transcript sweep at rest (audit-p0 A1): immediately after the session
# completes — success or failure — before every post-exec restore/exit
# path below, so no exit branch (review-outcome, scripted-commit, restore
# failure, final rc) can skip it. Best-effort: warns only, rc preserved.
sweep_session_transcripts || true
# Session-creation marker write (R3): post-spawn, only when the RAW
# spawn rc==0 (spawn_rc, captured before plan integrity may rewrite rc)
# and this run derived created (generated-id path, no pre-existing
# marker). A failed spawn leaves no marker (next run still says
# created); a write failure warns only and never changes the outcome.
if [ "$LANE" != "smoke" ] && [ -z "$SESSION_ID" ] && [ "$SESSION_CREATED" = "1" ] && [ "$spawn_rc" -eq 0 ]; then
  : >"$ROLE_DIR/session-created" 2>/dev/null \
    || echo "opencode-exec: WARN: cannot write session-created marker in $ROLE_DIR; dispatch outcome unchanged" >&2
fi
# Runtime-facts (audit-p0 A4): append the same pre-exec block to last-run
# post-run (advisory evidence copy; redaction failure warns only and never
# changes the dispatch outcome/rc, like the transcript sweep above).
if [ -n "${RUNTIME_FACTS:-}" ]; then
  printf '%s\n' "$RUNTIME_FACTS" | secret_redact_all >>"$STATE/last-run.txt" \
    || echo "opencode-exec: WARN: could not append runtime facts to $STATE/last-run.txt; dispatch outcome unchanged" >&2
fi
# Session-creation NOTE (R3): append the note for the effective session
# id — generated id: created/continued by the marker; explicit
# --session-id: 'explicit' only (no created/continued claim). Same
# redacted append pattern as runtime facts; failure warns only and never
# changes the dispatch outcome/rc. Smoke has no persistent session: no note.
if [ "$LANE" != "smoke" ]; then
  if [ -n "$SESSION_ID" ]; then
    _session_note_word="explicit"
  elif [ "$SESSION_CREATED" = "1" ]; then
    _session_note_word="created"
  else
    _session_note_word="continued"
  fi
  printf 'session=%s %s\n' "$EFFECTIVE_SESSION_ID" "$_session_note_word" \
    | secret_redact_all >>"$STATE/last-run.txt" \
    || echo "opencode-exec: WARN: could not append session note to $STATE/last-run.txt; dispatch outcome unchanged" >&2
fi
# record_review_verdict: marker parse + outcome append (globals: rc _outcome_sha _marker_class)
record_review_verdict() {
# Outcome-bound review evidence (audit-p0 G1, P0-1/P0-6; S2 marker):
# after the S1 integrity check above, a review-lane run
# (lane review|review-fallback, agent plan) must end its captured output
# with exactly `SABO_RESULT status=approved|rejected head=<40hex>` as the
# LAST non-empty line, head bound to the dispatch-dir HEAD at completion
# (captured BEFORE branch restore, which would move HEAD).
# approved+match+rc0 -> 'ok' row (col value unchanged for pr-gate
# back-compat); rejected+match+rc0 -> 'rejected' row, dispatch rc stays
# 0 with a WARN; both carry evidence_class=marker (ADR-016, 8th col).
# Missing/malformed/not-last marker, head mismatch, or rc!=0 ->
# 'unverified' row with evidence_class in {missing,malformed,mismatch,
# rc-nonzero} (rc-nonzero whenever child rc!=0 regardless of marker;
# unreadable capture folds into missing), FAIL on stderr naming the
# class (capture content never echoed), rc 0 becomes 1 (nonzero rc
# preserved). Latest row wins in pr-gate: an unverified row revokes an
# earlier ok for the same ticket+head (ADR-016).
# Build/other lanes write nothing here. Append failure only warns: the
# review already happened, so it must never mask rc.
case "$LANE" in
  review|review-fallback)
    _outcome_sha="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
    _outcome_file="$STATE_ROOT/review-outcomes.tsv"
    _capture_file="${REVIEW_CAPTURE_FILE-$STATE/review-output.txt}"
    _marker_line=""
    if [ -r "$_capture_file" ]; then
      _marker_line="$(awk '{sub(/\r$/,"")} NF { line=$0 } END { print line }' "$_capture_file" 2>/dev/null || true)"
    fi
    _marker_line="${_marker_line%$'\r'}"
    _verdict=""; _verdict_head=""
    if [[ "$_marker_line" =~ ^SABO_RESULT\ status=(approved|rejected)\ head=([0-9a-f]{40})$ ]]; then
      _verdict="${BASH_REMATCH[1]}"
      _verdict_head="${BASH_REMATCH[2]}"
    fi
    _marker_class=""
    if [ -n "$_verdict" ]; then
      if [ "$_verdict_head" != "$_outcome_sha" ]; then
        _marker_class="mismatch"
      elif [ "$rc" -ne 0 ]; then
        _marker_class="rc-nonzero"
      fi
    elif [[ "$_marker_line" == SABO_RESULT\ * ]] || { [ -r "$_capture_file" ] && grep -qF 'SABO_RESULT ' "$_capture_file" 2>/dev/null; }; then
      _marker_class="malformed"
    else
      _marker_class="missing"
    fi
    # ADR-016: nonzero child rc is its own evidence class regardless of
    # marker content (a crashed reviewer proves nothing about the head).
    if [ "$rc" -ne 0 ]; then
      _marker_class="rc-nonzero"
    fi
    if [ -z "$_marker_class" ]; then
      _row_outcome="ok"
      [ "$_verdict" = "rejected" ] && _row_outcome="rejected"
      if ! ledger_append_locked "$_outcome_file" \
          "$(printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class')" \
          "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$_outcome_sha" "$_row_outcome" "$MODEL" "$LANE" "marker"; then
        echo "opencode-exec: WARN: could not append review outcome to $_outcome_file for ticket $TICKET; review dispatch exit preserved" >&2
      fi
      if [ "$_row_outcome" = "rejected" ]; then
        echo "opencode-exec: WARN: review verdict rejected for ticket $TICKET head=$_outcome_sha; recorded rejected outcome in $_outcome_file (dispatch rc 0)" >&2
      fi
    else
      # ADR-016: failure classes still record durable evidence — an
      # 'unverified' row (latest-wins revokes any earlier ok for this
      # ticket+head in pr-gate) instead of no row. Append failure only
      # warns; rc behavior unchanged.
      if ! ledger_append_locked "$_outcome_file" \
          "$(printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\tevidence_class')" \
          "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$_outcome_sha" "unverified" "$MODEL" "$LANE" "$_marker_class"; then
        echo "opencode-exec: WARN: could not append unverified review outcome to $_outcome_file for ticket $TICKET; review dispatch exit preserved" >&2
      fi
      echo "opencode-exec: FAIL: review verdict marker $_marker_class for ticket $TICKET in $REAL_DIR (child rc=$rc; capture at $_capture_file); unverified review outcome recorded" >&2
      if [ "$rc" -eq 0 ]; then rc=1; fi
    fi
    ;;
esac
return 0
}

record_review_verdict
# record_as_run_review: as-run record + delivery receipt (globals: _outcome_sha)
record_as_run_review() {
# As-run reviewer model evidence (deerflow-port S3): after the marker
# outcome block, record which model actually served this review session
# into $STATE_ROOT/review-model-checks.tsv (latest-wins sidecar; the
# checker maps every evidence gap to an 'unknown' row and pr-merge
# stamps ok as-run models, stamps '(unverified)' on unknown, and
# refuses merge on mismatch). Best-effort: warns only, rc preserved.
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  _review_checker="$ROOT/scripts/check-review-model.sh"
  if [ -x "$_review_checker" ]; then
    _review_rc=0
    bash "$_review_checker" --record "$MODEL_STATE/data/opencode/opencode.db" "${EFFECTIVE_SESSION_ID:-}" \
      "$REVIEW_PRE_MAX" "$REVIEW_WIN_START" "$REVIEW_WIN_END" "$MODEL" "$TICKET" "$REPO_LOG" "${_outcome_sha:-}" \
      "$STATE_ROOT/review-model-checks.tsv" || _review_rc=$?
    if [ "$_review_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: as-run review model record failed (exit $_review_rc) for ticket $TICKET; dispatch outcome unchanged" >&2
    fi
  else
    echo "opencode-exec: WARN: check-review-model.sh missing at $_review_checker; as-run review evidence not recorded for ticket $TICKET" >&2
  fi
  # Delivery receipt (deerflow-port S4): after the as-run record (so
  # the receipt sees the freshest sidecar), build the zero-token
  # receipt for this ticket+head into the run dir. Evidence, not a
  # gate: missing builder or build failure warns only, rc preserved.
  _receipt_bin="$ROOT/scripts/delivery-receipt.sh"
  if [ -x "$_receipt_bin" ] && [ -n "${_outcome_sha:-}" ]; then
    _receipt_rc=0
    bash "$_receipt_bin" --ticket "$TICKET" --repo "$REPO_LOG" --head "$_outcome_sha" \
      --state-dir "$STATE_ROOT" || _receipt_rc=$?
    if [ "$_receipt_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: delivery receipt build failed (exit $_receipt_rc) for ticket $TICKET; dispatch outcome unchanged" >&2
    fi
  elif [ ! -x "$_receipt_bin" ]; then
    echo "opencode-exec: WARN: delivery-receipt.sh missing at $_receipt_bin; receipt not built for ticket $TICKET" >&2
  fi
fi
return 0
}

record_as_run_review
# run_scripted_commit: scripted stage/scan/commit/push invocation (globals: rc _scripted_exit _credential_blocked)
run_scripted_commit() {
# Scripted stage/scan/commit/push (audit-p0 G7): editing (non-plan) lanes
# with exec rc==0 leave changes uncommitted; the wrapper now stages,
# credential-scans, commits with the deterministic template, and pushes
# via scripted-commit.sh. Outcomes: 0/10 proceed to the restore flow
# below; 21 credential-blocked skips the stash (credential material must
# not enter stash history silently: ledger row BLOCKED-CREDENTIAL, tree
# left dirty unstaged on the ticket branch, wrapper exit 1 when rc==0);
# 22 wrong-branch / 23 push-failed / other fall through to the existing
# dirty-finish handling for leftovers (23: tree is clean post-commit so
# restore proceeds). Wrapper exit mapping (should-fix 3): when exec rc==0
# the wrapper exits with the helper code for 22/23/24 (21 keeps its
# existing exit-1 semantics; a nonzero exec rc always wins). A 21 from
# the helper's post-commit gitleaks range scan needs no unstage step
# (already committed): it takes the same no-stash credential-blocked
# handling (BLOCKED-CREDENTIAL ledger row when the tree is dirty), the
# local commit stays unpushed on the ticket branch, and the wrapper
# exits 1. Plan lanes never call the helper. The exempt-aware
# dirty_lines gate keeps platform-root ATTENTION/RISK-LOG-only dirt out
# of the helper (the helper itself re-applies the same exemption at the
# platform root before staging).
_credential_blocked=0
_scripted_exit=0
if [ "$rc" -eq 0 ] && [ "$AGENT" != "plan" ]; then
  _pre_rc=0
  _pre_dirty="$(dirty_lines "$REAL_DIR")" || _pre_rc=$?
  if [ "$_pre_rc" -eq 0 ] && [ -n "$_pre_dirty" ]; then
    _sc_err=""
    _sc_out=""
    _sc_rc=0
    _sc_err="$(mktemp 2>/dev/null || true)"
    if [ -n "$_sc_err" ]; then
      _sc_out="$(scripted_commit_push "$REAL_DIR" "$BRANCH" "$TICKET" "$(scripted_commit_message_of "$LANE" "$TICKET")" 2>"$_sc_err")" || _sc_rc=$?
      cat "$_sc_err" >&2 2>/dev/null || true
      rm -f "$_sc_err"
    else
      scripted_commit_push "$REAL_DIR" "$BRANCH" "$TICKET" "$(scripted_commit_message_of "$LANE" "$TICKET")" >/dev/null || _sc_rc=$?
    fi
    case "$_sc_rc" in
      0)
        echo "opencode-exec: scripted commit pushed ${_sc_out:-unknown} on $BRANCH for ticket $TICKET" >&2 ;;
      10) ;;
      21)
        _credential_blocked=1
        _scripted_exit=1
        echo "opencode-exec: FAIL: credential scan blocked scripted commit for ticket $TICKET on $BRANCH; staged-scan block leaves tree dirty unstaged, range-scan block leaves its local commit unpushed (no stash either way); wrapper exit 1 (exec rc 0)" >&2 ;;
      22)
        _scripted_exit=22
        echo "opencode-exec: FAIL: scripted commit wrong-branch (exit 22) for ticket $TICKET; falling through to dirty-finish handling for leftovers; wrapper exit 22 (exec rc 0)" >&2 ;;
      23)
        _scripted_exit=23
        echo "opencode-exec: FAIL: scripted push failed (exit 23) for ticket $TICKET; local commit ${_sc_out:-unknown} on $BRANCH exists, tree clean post-commit, restore proceeds; wrapper exit 23 (exec rc 0)" >&2 ;;
      24)
        _scripted_exit=24
        echo "opencode-exec: FAIL: scripted commit failed (exit 24) for ticket $TICKET; falling through to dirty-finish handling for leftovers; wrapper exit 24 (exec rc 0)" >&2 ;;
      *)
        echo "opencode-exec: WARN: scripted commit failed (exit $_sc_rc) for ticket $TICKET; falling through to dirty-finish handling for leftovers" >&2 ;;
    esac
  fi
fi
return 0
}

run_scripted_commit
# Per-run outcomes (S2, ALL lanes): capture HEAD HERE (pre-restore var,
# after any scripted commit so a build row binds the committed head) and
# append the row at the FINAL exit points below with the FINAL wrapper
# rc (post-integrity, post-marker, after the scripted-commit mapping
# _scripted_exit 21/22/23/24, and after restore-failure mapping). The
# restore checkout below moves HEAD to the base branch, so the row must
# use this captured var. Consumed by dispatch-guard.sh --batch (smoke)
# and orchestrator-governor.sh (merge/transport), fail-closed on rc/=0
# rows only. Single printf append; header created on first use. Append
# failure warns only (rc preserved) — consumers then simply find no row.
_dispatch_head="$(git -C "$REAL_DIR" rev-parse HEAD 2>/dev/null || true)"
_dispatch_outcomes_file="$STATE_ROOT/dispatch-outcomes.tsv"
write_dispatch_outcome() { # <final-rc>: append the one outcomes row (locked)
  local _orc="${1:-$rc}"
  if ! ledger_append_locked "$_dispatch_outcomes_file" \
      "$(printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha')" \
      "$(date +%s)" "$(date -u +%FT%TZ)" "$TICKET" "$LANE" "$REPO_LOG" "$_orc" "$_dispatch_head"; then
    echo "opencode-exec: WARN: could not append run outcome to $_dispatch_outcomes_file for ticket $TICKET; dispatch exit preserved" >&2
  fi
  return 0
}
# restore_and_finish: restore pre-dispatch branch (globals: RESTORE_BRANCH _restored_current _restored_dirty _dirty_status_rc)
restore_and_finish() {
# Restore the pre-dispatch branch (falling back to BASE) whenever the tree
# is clean and the checkout is not already there — even if the agent
# switched branches cleanly — so runs never strand the main checkout.
_restored_current="$(git -C "$REAL_DIR" branch --show-current 2>/dev/null || true)"
_dirty_status_rc=0
_restored_dirty="$(dirty_lines "$REAL_DIR")" || _dirty_status_rc=$?
RESTORE_BRANCH="${START_BRANCH:-$BASE}"
case "$RESTORE_BRANCH" in
  ""|opencode/*) RESTORE_BRANCH="$BASE" ;;
esac
# E1: a failed post-run git status is dirty/unknown, never clean.
if [ "$_dirty_status_rc" -ne 0 ]; then
  echo "opencode-exec: WARN: git status failed (exit $_dirty_status_rc) in $REAL_DIR after run; treating tree as dirty/unknown" >&2
  _restored_dirty="git-status-failed"
fi
# E4 dirty finish: stash the leftovers under the ticket ID, ledger the
# strand, and file an ACTION ticket, so a half-finished run never blocks
# the repo silently until a human notices a warning. Executor exit code
# is preserved exactly in every branch below (ledger/ticket/stash
# failures warn only). The platform-root ATTENTION/RISK-LOG exemption
# already ran inside dirty_lines, so exempt-only dirt never stashes.
return 0
}

restore_and_finish
dirty_finish_ticket_file() { # <stash_ref> <summary> <action>
  local _f
  _f="$STATE_ROOT/tickets/$(queue_slug "${REPO_LOG:-platform}")__$TICKET-dirty-finish.md"
  mkdir -p "$STATE_ROOT/tickets" || return 1
  {
    printf '# ACTION dirty-finish ticket=%s\n\n' "$TICKET"
    printf 'Kind: ACTION\nTicket: %s\nDir: %s\nBranch: %s\nRestore branch: %s\nStash: %s\n\n' \
      "$TICKET" "$REAL_DIR" "${_restored_current:--}" "$RESTORE_BRANCH" "$1"
    printf '%s\n\n%s\n' "$2" "$3"
  } >"$_f"
}
dirty_finish_ticket() { # <stash_ref>
  local _ref="$1" _bin="${OPENCODE_EXEC_TICKET_BIN:-$ROOT/scripts/ticket.sh}"
  local _tok _summary _action _t_rc=0 _t_out=""
  _tok="$(printf '%s' "${REPO_LOG:-platform}" | tr '/' '_' | tr -c 'A-Za-z0-9_.-' '_')"
  [ -n "$_tok" ] || _tok="platform"
  _summary="dirty-finish ticket=$TICKET stash=$_ref"
  if [ "$_ref" = "BLOCKED-CREDENTIAL" ]; then
    # Credential-blocked (G7): name blocked file PATHS only, never values.
    _blocked_paths="$(printf '%s\n' "${_restored_dirty:-}" | sed 's/^...//' | paste -sd' ' - 2>/dev/null || true)"
    _action="Credential scan blocked the scripted commit for ticket $TICKET in $REAL_DIR; no commit, no stash (credential material must not enter stash history). Blocked file paths: ${_blocked_paths:-unknown}. Tree left dirty unstaged on branch ${_restored_current:--}. Inspect those files, remove the credential material yourself, then rerun or commit manually; restore branch $RESTORE_BRANCH only once the tree is clean."
  elif [ "$_ref" = "FAILED" ]; then
    _action="Dirty finish for ticket $TICKET in $REAL_DIR; stash FAILED. Inspect manually (git -C $REAL_DIR status), commit or stash the changes, then restore branch $RESTORE_BRANCH."
  else
    _action="Dirty finish for ticket $TICKET in $REAL_DIR stashed as $_ref. Restore with: git -C $REAL_DIR stash apply $_ref; inspect, commit or drop, then restore branch $RESTORE_BRANCH."
  fi
  if [ -x "$_bin" ]; then
    _t_out="$(bash "$_bin" new --category ACTION --repo "$_tok" --branch "${_restored_current:--}" --summary "$_summary" --action "$_action" 2>&1)" || _t_rc=$?
    if [ "$_t_rc" -ne 0 ]; then
      echo "opencode-exec: WARN: dirty-finish ACTION ticket creation failed (exit $_t_rc) for ticket $TICKET: $_t_out; executor exit preserved" >&2
      dirty_finish_ticket_file "$_ref" "$_summary" "$_action" \
        || echo "opencode-exec: WARN: dirty-finish ticket file fallback also failed for ticket $TICKET; executor exit preserved" >&2
    fi
  else
    dirty_finish_ticket_file "$_ref" "$_summary" "$_action" \
      || echo "opencode-exec: WARN: dirty-finish ticket file failed for ticket $TICKET; executor exit preserved" >&2
  fi
}
# finalize_run: dirty-finish + final outcome/exit (globals: rc _scripted_exit _final_rc)
finalize_run() {
if [ -n "$_restored_dirty" ]; then
  _df_ts="$(date +%s)"
  _df_iso="$(date -u -d "@$_df_ts" +%FT%TZ 2>/dev/null || date -u +%FT%TZ)"
  if [ "$_dirty_status_rc" -eq 0 ]; then
    _df_files="$(printf '%s\n' "$_restored_dirty" | grep -c . || true)"
  else
    _df_files=-1
  fi
  _stash_rc=0
  # Platform root (same condition as dirty_lines exemption): exempt
  # ATTENTION.md/RISK-LOG.md stay in the tree untouched, never swept
  # into the dirty-finish stash; all other dirt (tracked + untracked)
  # is stashed as before. Non-root behavior unchanged.
  if [ "$_credential_blocked" = "1" ]; then
    # G7 credential-blocked: do NOT stash. Sentinel rc keeps the tree
    # dirty below (no branch restore), ledger ref is BLOCKED-CREDENTIAL.
    _stash_rc=21
    _stash_ref="BLOCKED-CREDENTIAL"
  elif [ "$REAL_DIR" = "$(cd "$ROOT" && pwd -P)" ]; then
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo dirty-finish ticket=$TICKET ts=$_df_ts" -- ':!ATTENTION.md' ':!RISK-LOG.md' >/dev/null 2>&1 || _stash_rc=$?
  else
    git -C "$REAL_DIR" stash push --include-untracked -m "sabo dirty-finish ticket=$TICKET ts=$_df_ts" >/dev/null 2>&1 || _stash_rc=$?
  fi
  if [ "$_credential_blocked" = "1" ]; then
    :
  elif [ "$_stash_rc" -eq 0 ]; then
    _stash_ref="$(git -C "$REAL_DIR" rev-parse 'stash@{0}' 2>/dev/null || true)"
    [ -n "$_stash_ref" ] || _stash_ref="unknown"
  else
    _stash_ref="FAILED"
  fi
  _df_ledger="$STATE_ROOT/dirty-finishes.tsv"
  if ! ledger_append_locked "$_df_ledger" \
      "$(printf 'ts_epoch\tts_iso\tticket\tdir\tbranch\tstash_ref\tdirty_files\texec_rc')" \
      "$_df_ts" "$_df_iso" "$TICKET" "$REAL_DIR" "${_restored_current:--}" "$_stash_ref" "$_df_files" "$rc"; then
    echo "opencode-exec: WARN: could not append dirty-finish ledger row to $_df_ledger for ticket $TICKET; executor exit preserved" >&2
  fi
  dirty_finish_ticket "$_stash_ref"
  if [ "$_credential_blocked" = "1" ]; then
    echo "opencode-exec: FAIL: credential-blocked dirty finish for ticket $TICKET in $REAL_DIR: NO stash made (stash_ref=BLOCKED-CREDENTIAL); checkout left dirty unstaged on ${_restored_current:-detached HEAD} — remove credential material from the blocked files, then commit manually and restore $RESTORE_BRANCH" >&2
  elif [ "$_stash_rc" -eq 0 ]; then
    echo "opencode-exec: WARN: dirty finish for ticket $TICKET in $REAL_DIR stashed as $_stash_ref; restoring branch $RESTORE_BRANCH" >&2
    _restored_dirty=""
  else
    echo "opencode-exec: WARN: checkout left on ${_restored_current:-detached HEAD} in $REAL_DIR (uncommitted changes after run); dirty-finish stash failed — commit, stash, or check out manually before the next dispatch" >&2
  fi
fi
if [ -z "$_restored_dirty" ] && [ "$_restored_current" != "$RESTORE_BRANCH" ]; then
  _restore_rc=0
  git -C "$REAL_DIR" checkout --quiet "$RESTORE_BRANCH" 2>/dev/null || _restore_rc=$?
  if [ "$_restore_rc" -ne 0 ]; then
    echo "opencode-exec: FAIL: could not restore branch $RESTORE_BRANCH in $REAL_DIR (checkout exit $_restore_rc); checkout left on ${_restored_current:-detached HEAD}" >&2
    # Preserve a nonzero executor rc (restore failure must not mask it);
    # rc==0 still surfaces the restore failure, or the G7 scripted
    # outcome (22/23/24 via _scripted_exit; credential-blocked never
    # reaches restore because the tree stays dirty). The outcomes row
    # carries this same final rc.
    if [ "$rc" -ne 0 ]; then
      _final_rc="$rc"
    elif [ "$_scripted_exit" -ne 0 ]; then
      _final_rc="$_scripted_exit"
    else
      _final_rc=1
    fi
    write_dispatch_outcome "$_final_rc"
    exit "$_final_rc"
  fi
fi
if [ "$rc" -eq 0 ] && [ "$_scripted_exit" -ne 0 ]; then
  _final_rc="$_scripted_exit"
else
  _final_rc="$rc"
fi
write_dispatch_outcome "$_final_rc"
exit "$_final_rc"
return 0
}

finalize_run
