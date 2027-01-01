#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # cross-file globals by design: _confirm_* assigned in entry gates; PLAN_PRE_DIGEST/SESSION_CREATED/spawn_rc assigned here, read in entry

# exec-spawn.sh - run-state setup + spawn helpers extracted from
# opencode-exec.sh (seam-splits S4). Function bodies verbatim from entry
# (S1 phase functions move whole, incl header comment + return 0).
# Sourced only by opencode-exec.sh: function definitions, no exec side effects.
#
# Globals contract:
#   Read: ROOT, STATE_ROOT, STATE, MODEL_STATE, ROLE_DIR, ROLE_SESSION_ID,
#     EFFECTIVE_SESSION_ID, SESSION_ID, ROLE, REAL_DIR, AUTH_FILE, BRANCH,
#     BASE, TASK_CLASS, ARCHITECT_REASON, LANE, MODEL, VARIANT, TITLE, AUTO,
#     AGENT, TICKET, REPO_LOG, TRUST_BLOCK, BRIEF_SHA256, OWNER_CONFIRMATION,
#     OPENCODE_BIN, _confirm_key, _confirm_head, _confirm_repo, RISK_LEVEL,
#     WORKSPACE_SLUG, EXEC_TIMEOUT_SEC (entry init, default 3600, 0=off),
#     EXEC_MODEL_PROXY (entry init, P2-5 gated proxy; 0=off default),
#     EXEC_SANDBOX_USER/UID/GID + EXEC_RUNTIME_ROOT (entry init, P2-6).
#     REPO_LOCK_FD inherited at call time.
#   Written: TASK (setup_run_state assembly rewrites it), RUNTIME_FACTS,
#     MODEL_STATE, ROLE, ROLE_DIR, ROLE_SESSION_ID,
#     EFFECTIVE_SESSION_ID, LOG_FILE, TS_EPOCH, TS_ISO, TITLE, REASON_LOG,
#     _confirm_ledger, args (array), REVIEW_CAPTURE_FILE, SESSION_CREATED,
#     REVIEW_WIN_START, REVIEW_WIN_END, REVIEW_PRE_MAX, PLAN_PRE_DIGEST,
#     PLAN_PRE_OK, rc, spawn_rc, _review_checker (spawn_executor window
#     capture); exported XDG_DATA_HOME, XDG_STATE_HOME,
#     XDG_CACHE_HOME, OPENCODE_DISABLE_AUTOUPDATE, OPENCODE_LANE,
#     OPENCODE_ROLE, OPENCODE_AGENT, OPENCODE_MODEL, OPENCODE_VARIANT,
#     OPENCODE_TICKET, OPENCODE_ORCHESTRATOR_MODEL,
#     OPENCODE_ORCHESTRATOR_VARIANT.
#   FDs touched: REPO_LOCK_FD inherited at call time and closed in spawn
#     children via {REPO_LOCK_FD}>&- redirections (wrapper keeps its own);
#     ledger lock via ledger_lock_acquire/release (dispatch-log append in
#     setup_run_state); trap state: spawn_executor clears the EXIT trap
#     (trap - EXIT) after the consume point, verbatim position.
#   External commands: git (snapshot git via plan_snapshot_digest),
#     timeout (GNU coreutils spawn wrap, when EXEC_TIMEOUT_SEC enabled),
#     mkdir, chmod, ln, date, printf, tee (capture pipelines), env, bash
#     (checker --pre-max invocation); entry helpers die,
#     dr_routing_orchestrator_model / dr_routing_orchestrator_variant
#     (dispatch-rules.sh); sourced fns build_runtime_facts (exec-facts.sh),
#     secret_redact_all (entry), queue_slug (queue-lib.sh),
#     plan_snapshot_digest (exec-sync.sh), owner_confirm_consumed /
#     owner_confirm_consume (owner-confirm.sh), ledger_lock_acquire /
#     ledger_lock_release / ledger_rotate_if_needed / ledger_index_upsert /
#     ledger_close_lock_fds (ledger-lib.sh).
#     sha256sum/awk/sort/find/mktemp/rm/readlink run inside
#     plan_snapshot_digest (exec-sync.sh), not directly here.

egress_rule_present() { # rc0 iff the per-user egress rule for EXEC_SANDBOX_USER is provisioned (iptables jump+owner DROP, or nft table); fail-closed false on any gap
  local _uid="${EXEC_SANDBOX_UID:-}" _lst=""
  [ -n "$_uid" ] || _uid="$(id -u "${EXEC_SANDBOX_USER:-}" 2>/dev/null || true)"
  [ -n "$_uid" ] || return 1
  if command -v iptables >/dev/null 2>&1; then
    iptables -C OUTPUT -j SABO-EGRESS >/dev/null 2>&1 || sudo -n iptables -C OUTPUT -j SABO-EGRESS >/dev/null 2>&1 || return 1
    _lst="$(iptables -S SABO-EGRESS 2>/dev/null || sudo -n iptables -S SABO-EGRESS 2>/dev/null || true)"
    [ -n "$_lst" ] || return 1
    # Same-line rule required (P2-7 fix): ONE -S line must carry both
    # the bounded --uid-owner <uid> and -j DROP (split RETURN/DROP
    # rules for other uids must not pass).
    printf '%s\n' "$_lst" | grep -qE -- "--uid-owner ${_uid}([[:space:]]|$).*-j DROP" || return 1
    return 0
  fi
  if command -v nft >/dev/null 2>&1; then
    _lst="$(nft list table inet sabo_egress 2>/dev/null || sudo -n nft list table inet sabo_egress 2>/dev/null || true)"
    [ -n "$_lst" ] || return 1
    printf '%s\n' "$_lst" | grep -qE -- "skuid ${_uid}([[:space:]]|,|\\)|$).*drop" || return 1
    return 0
  fi
  return 1
}

validate_egress() { # P2-7: EXEC_EGRESS_FIREWALL=1 requires EXEC_SANDBOX_USER; presence required when sandbox active (test flag off)
  [ "${EXEC_EGRESS_FIREWALL:-0}" = "1" ] || return 0
  if [ -z "${EXEC_SANDBOX_USER:-}" ]; then
    echo "opencode-exec: FAIL: EXEC_EGRESS_FIREWALL=1 requires EXEC_SANDBOX_USER set (egress rules are per-user); set EXEC_SANDBOX_USER (see scripts/exec-user-setup.sh) or unset EXEC_EGRESS_FIREWALL; refusing fail-closed" >&2
    exit 64
  fi
  if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
    return 0 # fixture seam: presence skipped under ROLE_SCOPE_ALLOW_TESTS=1 (same class as the drop)
  fi
  if ! egress_rule_present; then
    echo "opencode-exec: FAIL: egress firewall rule for $EXEC_SANDBOX_USER not present (EXEC_EGRESS_FIREWALL=1); run scripts/exec-user-setup.sh --egress to provision it; refusing fail-closed" >&2
    exit 64
  fi
}

validate_sandbox_user() { # P2-6a entry validation: EXEC_SANDBOX_USER nonempty requires EXEC_MODEL_PROXY=1 + (unless test-hook flag) resolvable user + sudo setpriv drop probe; stores EXEC_SANDBOX_UID/GID for P2-6b; dies 64 fail-closed
  EXEC_SANDBOX_UID=""; EXEC_SANDBOX_GID=""
  [ -n "${EXEC_SANDBOX_USER:-}" ] || return 0
  if [ "${EXEC_MODEL_PROXY:-0}" != "1" ]; then
    echo "opencode-exec: FAIL: EXEC_SANDBOX_USER=$EXEC_SANDBOX_USER requires EXEC_MODEL_PROXY=1 (sandboxed children must not see real provider keys); set EXEC_MODEL_PROXY=1 in $ROOT/scripts/workspace.conf or unset EXEC_SANDBOX_USER; refusing fail-closed" >&2
    exit 64
  fi
  if declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; then
    return 0 # fixture seam: existence/probe skipped under ROLE_SCOPE_ALLOW_TESTS=1 (drop disabled there too, P2-6b)
  fi
  EXEC_SANDBOX_UID="$(id -u "$EXEC_SANDBOX_USER" 2>/dev/null)" || {
    echo "opencode-exec: FAIL: EXEC_SANDBOX_USER=$EXEC_SANDBOX_USER does not exist; run scripts/exec-user-setup.sh to provision it; refusing fail-closed" >&2
    exit 64
  }
  EXEC_SANDBOX_GID="$(id -g "$EXEC_SANDBOX_USER" 2>/dev/null)" || {
    echo "opencode-exec: FAIL: cannot resolve gid for EXEC_SANDBOX_USER=$EXEC_SANDBOX_USER; run scripts/exec-user-setup.sh; refusing fail-closed" >&2
    exit 64
  }
  local _sb_id_bin="/usr/bin/id" _sb_probe=""
  [ -x "$_sb_id_bin" ] || _sb_id_bin="$(command -v id || true)"
  if command -v timeout >/dev/null 2>&1; then
    _sb_probe="$(timeout 10 sudo -n setpriv --reuid="$EXEC_SANDBOX_UID" --regid="$EXEC_SANDBOX_GID" --clear-groups --no-new-privs "$_sb_id_bin" -u 2>/dev/null)" || _sb_probe=""
  else
    _sb_probe="$(sudo -n setpriv --reuid="$EXEC_SANDBOX_UID" --regid="$EXEC_SANDBOX_GID" --clear-groups --no-new-privs "$_sb_id_bin" -u 2>/dev/null)" || _sb_probe=""
  fi
  if [ "$_sb_probe" != "$EXEC_SANDBOX_UID" ]; then
    echo "opencode-exec: FAIL: cannot verify sudo setpriv drop to $EXEC_SANDBOX_USER (uid $EXEC_SANDBOX_UID, probe output '$_sb_probe'); run scripts/exec-user-setup.sh and grant passwordless sudo for setpriv; refusing fail-closed" >&2
    exit 64
  fi
  if [ ! -d "${EXEC_RUNTIME_ROOT:-}" ]; then
    echo "opencode-exec: FAIL: EXEC_RUNTIME_ROOT '${EXEC_RUNTIME_ROOT:-}' does not exist; run scripts/exec-user-setup.sh to create it; refusing fail-closed" >&2
    exit 64
  fi
  if [ ! -x "$EXEC_RUNTIME_ROOT" ] || [ ! -w "$EXEC_RUNTIME_ROOT" ]; then
    echo "opencode-exec: FAIL: EXEC_RUNTIME_ROOT '$EXEC_RUNTIME_ROOT' is not traversable/writable by the invoker (sabo-exec supplementary group not active in this shell?); activate with 'sg sabo-exec' or re-login after scripts/exec-user-setup.sh; refusing fail-closed" >&2
    exit 64
  fi
}

stop_model_proxy() { # TERM pidfile proxy, short reap wait, KILL fallback, rm runtime files; safe when absent/stale, warn-only
  if [ -z "${STATE:-}" ] || [ ! -f "$STATE/proxy.pid" ]; then
    [ -n "${STATE:-}" ] && rm -f "$STATE/proxy.port" "$STATE/proxy.token"
    return 0
  fi
  local _pid="" _n=0 _st=""
  _pid="$(cat "$STATE/proxy.pid" 2>/dev/null || true)"
  case "$_pid" in
    ''|*[!0-9]*) ;;
    *)
      # Recycled-pid guard: never signal a pid whose cmdline is not our proxy.
      if ! tr '\0' ' ' <"/proc/$_pid/cmdline" 2>/dev/null | grep -qF 'model-proxy.py'; then
        echo "opencode-exec: WARN: pidfile pid $_pid does not look like model-proxy.py; skipping signal, removing runtime files" >&2
        rm -f "$STATE/proxy.pid" "$STATE/proxy.port" "$STATE/proxy.token"
        return 0
      fi
      kill "$_pid" 2>/dev/null || true
      while [ "$_n" -lt 20 ]; do
        kill -0 "$_pid" 2>/dev/null || break
        _st="$(awk '{print $3}' "/proc/$_pid/stat" 2>/dev/null || true)"
        [ "$_st" = "Z" ] && break
        sleep 0.1; _n=$((_n + 1))
      done
      kill -0 "$_pid" 2>/dev/null || true
      _st="$(awk '{print $3}' "/proc/$_pid/stat" 2>/dev/null || true)"
      if [ -n "$_st" ] && [ "$_st" != "Z" ]; then kill -9 "$_pid" 2>/dev/null || true; fi
      wait "$_pid" 2>/dev/null || true ;;
  esac
  rm -f "$STATE/proxy.pid" "$STATE/proxy.port" "$STATE/proxy.token"
}

start_model_proxy() { # (re)start the key-injecting proxy + dummy auth + _proxy_cfg (P2-5; called at setup and before each verify-repair respawn, v1 step 3 fix)
  [ "${EXEC_MODEL_PROXY:-0}" = "1" ] || return 0
_proxy_cfg=""; _proxy_pid=""
if [ "${EXEC_MODEL_PROXY:-0}" = "1" ]; then
  _proxy_provider="${MODEL%%/*}"
  case "$_proxy_provider" in
    opencode-go) _proxy_upstream="https://opencode.ai/zen/go/v1" ;;
    nvidia) _proxy_upstream="https://integrate.api.nvidia.com/v1" ;;
    *) echo "opencode-exec: FAIL: EXEC_MODEL_PROXY=1 but no upstream base mapped for model provider '$_proxy_provider' (MODEL=$MODEL); refusing fail-closed" >&2; return 1 ;;
  esac
  [ -f "$ROOT/scripts/model-proxy.py" ] || { echo "opencode-exec: FAIL: EXEC_MODEL_PROXY=1 but $ROOT/scripts/model-proxy.py is missing; refusing fail-closed" >&2; return 1; }
  command -v python3 >/dev/null 2>&1 || { echo "opencode-exec: FAIL: EXEC_MODEL_PROXY=1 but python3 not found on PATH (model proxy requires it); refusing fail-closed" >&2; return 1; }
  _proxy_port_file="$STATE/proxy.port"; _proxy_token_file="$STATE/proxy.token"
  stop_model_proxy || true # stale-clear any previous attempt's runtime files
  nohup python3 "$ROOT/scripts/model-proxy.py" --port-file "$_proxy_port_file" --token-file "$_proxy_token_file" --upstream-base "$_proxy_upstream" --auth-file "$AUTH_FILE" --provider "$_proxy_provider" --parent-pid $$ >/dev/null 2>"$STATE/proxy.log" &
  _proxy_pid=$!
  printf '%s\n' "$_proxy_pid" >"$STATE/proxy.pid"
  _proxy_wait=0
  while [ ! -s "$_proxy_port_file" ] || [ ! -s "$_proxy_token_file" ]; do
    if ! kill -0 "$_proxy_pid" 2>/dev/null || [ "$(awk '{print $3}' "/proc/$_proxy_pid/stat" 2>/dev/null || true)" = "Z" ]; then
      echo "opencode-exec: FAIL: model proxy died during startup (pid $_proxy_pid, see $STATE/proxy.log); refusing fail-closed" >&2; return 1
    fi
    _proxy_wait=$((_proxy_wait + 1))
    if [ "$_proxy_wait" -gt 50 ]; then
      kill "$_proxy_pid" 2>/dev/null || true
      echo "opencode-exec: FAIL: model proxy did not come up within ~5s (see $STATE/proxy.log); refusing fail-closed" >&2; return 1
    fi
    sleep 0.1
  done
  _proxy_port="$(cat "$_proxy_port_file")"; _proxy_token="$(cat "$_proxy_token_file")"
  case "$_proxy_port" in ''|*[!0-9]*) echo "opencode-exec: FAIL: model proxy wrote an invalid port file; refusing fail-closed" >&2; return 1 ;; esac
  case "$_proxy_token" in ''|*[!0-9a-f]*) echo "opencode-exec: FAIL: model proxy wrote an invalid token file; refusing fail-closed" >&2; return 1 ;; esac
  rm -f "$MODEL_STATE/data/opencode/auth.json"
  printf '{"%s":{"type":"api","key":"%s"}}' "$_proxy_provider" "$_proxy_token" >"$MODEL_STATE/data/opencode/auth.json"
  if [ "$_sandbox_on" -eq 1 ]; then chmod 644 "$MODEL_STATE/data/opencode/auth.json"; else chmod 600 "$MODEL_STATE/data/opencode/auth.json"; fi
  _proxy_cfg="{\"provider\":{\"$_proxy_provider\":{\"options\":{\"baseURL\":\"http://127.0.0.1:$_proxy_port/${_proxy_upstream#*://*/}\",\"apiKey\":\"$_proxy_token\"}}}}"
fi
}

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
# MODEL_STATE split (R3, ADR-015 as amended v1 step 4; P2-2 carve-out
# below): smoke keeps the ephemeral per-run XDG trio; every other lane
# uses the persistent per-(repo x role x ticket) dir (role = lane minus
# -fallback suffix; repair/retry of the same ticket reuses it) EXCEPT review lanes,
# which are ephemeral per-run since sonnet-audit-2 P2-2 (C2 acceptance:
# two review tickets/commits never share a session). AUTH_FILE was
# resolved at the top, before this XDG override — only the trio
# target changes.
# Sandbox layout (P2-6b): when the drop is active (sandbox user set and
# test-hook flag off), model-state dirs live under EXEC_RUNTIME_ROOT
# (group-writable runtime tree) instead of the ledger STATE_ROOT tree.
_sandbox_on=0; _state_base="$STATE_ROOT"
if [ -n "${EXEC_SANDBOX_USER:-}" ] && ! { declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; }; then
  _sandbox_on=1; _state_base="$EXEC_RUNTIME_ROOT"
fi
if [ "$LANE" = "smoke" ]; then
  if [ "$_sandbox_on" -eq 1 ]; then
    MODEL_STATE="$EXEC_RUNTIME_ROOT/smoke/${TICKET}-$$"
  else
    MODEL_STATE="$STATE"
  fi
elif [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  # Ephemeral review session (P2-2): fresh dir + fresh session id per
  # dispatch (epoch+pid suffix; ticket is kebab-validated in the entry
  # before spawn, so the id stays charset-safe). No persistent role
  # dir, no session-created marker read/write for review lanes.
  _eph_epoch="$(date +%s 2>/dev/null || printf '0')"
  case "$_eph_epoch" in ''|*[!0-9]*) _eph_epoch=0 ;; esac
  ROLE=""
  ROLE_DIR=""
  ROLE_SESSION_ID="ses_$(queue_slug "$REPO_LOG")_review_${TICKET}_${_eph_epoch}$$"
  MODEL_STATE="$_state_base/review-sessions/$(queue_slug "$REPO_LOG")__${TICKET}-${_eph_epoch}-$$"
else
  ROLE="${LANE%-fallback}"
  ROLE_DIR="$_state_base/sessions/$(queue_slug "$REPO_LOG")__${ROLE}__${TICKET}"
  ROLE_SESSION_ID="ses_$(queue_slug "$REPO_LOG")_${ROLE}_${TICKET}"
  MODEL_STATE="$ROLE_DIR"
fi
# Effective session id (single source for the last-run header, the spawn
# --session arg, and the post-run NOTE): explicit --session-id wins, else
# the generated id (per-(repo x role x ticket) persistent, or the unique
# ephemeral review id above); empty only for smoke without an explicit
# id (header records '-', spawn uses --title).
if [ -n "$SESSION_ID" ]; then
  EFFECTIVE_SESSION_ID="$SESSION_ID"
elif [ "$LANE" != "smoke" ]; then
  EFFECTIVE_SESSION_ID="$ROLE_SESSION_ID"
fi
# PF2a run tag: unique per dispatch; spawn children inherit it (ambient, or
# via the env -i allowlist below in sandbox mode) so finalize can kill
# tagged background orphans by /proc environ scan (exec-outcome.sh).
SABO_RUN_ID="${TICKET}-$(date +%s 2>/dev/null || printf '0')-$$"; export SABO_RUN_ID
mkdir -p "$MODEL_STATE/data/opencode" "$MODEL_STATE/state" "$MODEL_STATE/cache"
# 0700 session storage at rest (audit-p0 A1): tighten the per-run dir,
# the model-state dir (role dir, or per-run dir for smoke), and the
# data/state/cache trio (XDG_* below; data/ holds the opencode session
# DB) on every dispatch — idempotent for existing dirs created loose by
# older runs. (gh dir above is already chmod 700.)
if [ "$_sandbox_on" -eq 1 ]; then
  chmod 700 "$STATE"
  # data/opencode + its log subdir pre-created group-writable BEFORE the
  # chown below: invoker-side auth symlink/dummy writes into
  # data/opencode and child log writes + invoker sweep mktemp/mv in log/
  # must both work cross-uid (P2-6b fix; mkdir above made them 0755).
  mkdir -p "$MODEL_STATE/data/opencode/log"
  chmod 2770 "$MODEL_STATE" "$MODEL_STATE/data" "$MODEL_STATE/state" "$MODEL_STATE/cache" "$MODEL_STATE/data/opencode" "$MODEL_STATE/data/opencode/log"
  # Hand the fresh trio to the sandbox user (still symlink-free: real
  # auth symlink/dummy is created below, after the chown, so chown -R
  # can never follow it to the real auth file).
  if [ "$EXEC_SANDBOX_UID" != "$(id -u)" ]; then
    sudo -n chown -R "$EXEC_SANDBOX_UID:$EXEC_SANDBOX_GID" "$MODEL_STATE" \
      || die "sandbox chown of $MODEL_STATE to $EXEC_SANDBOX_USER failed; run scripts/exec-user-setup.sh and grant passwordless sudo for chown; refusing fail-closed"
  fi
else
  chmod 700 "$STATE" "$MODEL_STATE" "$MODEL_STATE/data" "$MODEL_STATE/state" "$MODEL_STATE/cache"
fi
# GC last-use (v1-s4 fix): refresh top-dir mtime every dispatch (mkdir/chmod
# do not), so GC's 7d age is last-use, not creation; ROLE_DIR when distinct.
touch "$MODEL_STATE" 2>/dev/null || true
if [ -n "${ROLE_DIR:-}" ] && [ "$ROLE_DIR" != "$MODEL_STATE" ]; then touch "$ROLE_DIR" 2>/dev/null || true; fi
ln -sfn "$AUTH_FILE" "$MODEL_STATE/data/opencode/auth.json"
# Model proxy (P2-5, gated EXEC_MODEL_PROXY=1, default OFF = zero change):
# owner-side key-injecting proxy on 127.0.0.1 (scripts/model-proxy.py);
# child auth becomes a dummy token file (real-auth symlink replaced) and
# provider baseURL points at the proxy via _proxy_cfg (merged into the
# spawn config in spawn_executor). Stopped post-spawn by stop_model_proxy;
# the proxy's --parent-pid watchdog reaps orphans on early dies.
# SCOPE NOTE (P2-5): this proves the wiring only -- the child still runs
# as the same uid until the P2-6 drop step, so it can still read the
# real auth file; the proxy bounds key use, it does not yet bound key
# READ. Upstream map: nvidia base is verbatim in the opencode binary;
# opencode-go's https://opencode.ai/zen/go/v1 is INFERRED from the
# binary's '/zen/go/v1/usage' string -- verify live before enabling
# EXEC_MODEL_PROXY in production (gated OFF by default contains it).
start_model_proxy || die "model proxy startup failed; refusing dispatch (EXEC_MODEL_PROXY=1)"
# Session-creation marker (R3; skipped entirely for review lanes,
# P2-2 ephemeral: no persistent role dir to mark): read pre-spawn, written post-spawn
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
# allowing read/glob/skill/question/webfetch/websearch (review lanes deny
# webfetch/websearch instead, S7 below), with sensitive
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
# Spawn timeout wrap (sonnet-audit S5/E1): EXEC_TIMEOUT_SEC (entry init,
# default 3600, 0 disables) wraps ONLY the model spawn in both arms via
# GNU timeout; rc124 flows the normal failure paths (no partial commit).
# Empty-array expansion is safe on bash >= 4.4.
local _spawn_timeout=()
if [ "${EXEC_TIMEOUT_SEC:-3600}" != "0" ]; then
  _spawn_timeout=(timeout --signal=TERM --kill-after=30s "${EXEC_TIMEOUT_SEC:-3600}s")
fi
# S2 capture (review lanes, local exec): tee stdout to the per-run capture file (0600) for machine verdict parsing; stderr goes to errtmp, replayed after the pipeline to spawn-output.err + inserted into review capture before the SABO_FILES block. pipefail preserves child rc.
# Every other lane tees stdout to spawn-output.txt; pump provider classification scans ONLY spawn-output.err.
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
SPAWN_CAPTURE_FILE="$STATE/spawn-output.txt"; SPAWN_ERR_FILE="$STATE/spawn-output.err"; _spawn_errtmp="$STATE/.spawn-stderr.$$" # stderr captured separately (v1s7): pump provider match scans ONLY .err
if ! { : >"$SPAWN_CAPTURE_FILE" && : >"$SPAWN_ERR_FILE" && chmod 600 "$SPAWN_CAPTURE_FILE" "$SPAWN_ERR_FILE"; } 2>/dev/null; then echo "opencode-exec: WARN: cannot create spawn capture $SPAWN_CAPTURE_FILE; spawning without it" >&2; SPAWN_CAPTURE_FILE=""; SPAWN_ERR_FILE=""; fi
# Session-creation marker (R3): generated-id path only (SESSION_ID
# empty); explicit --session-id runs never read/write it. Pre-spawn
# only READ the marker to derive SESSION_CREATED: a regular marker file
# means the role session was already created by an earlier generated
# run (continued); anything else is treated as created by this run.
# The marker WRITE happens post-spawn, only on raw spawn rc==0 (see
# below), so a spawn that fails leaves no marker and the next run still
# says created.
if [ "$LANE" != "smoke" ] && [ "$LANE" != "review" ] && [ "$LANE" != "review-fallback" ] && [ -z "$SESSION_ID" ]; then
  if [ -f "$ROLE_DIR/session-created" ]; then
    SESSION_CREATED=0
  else
    SESSION_CREATED=1
  fi
fi
# As-run review window (deerflow-port S3): review lanes only. Capture
# the spawn-start epoch and the pre-spawn max session_message id anchor
# for the session DB (fresh per-run DB since P2-2: pre-max is 0, so the
# checker slices the whole DB by the run window), so the post-run
# checker can slice this run's rows out. Best-effort: any gap (no
# checker/DB/python3) degrades to verdict unknown downstream.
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
# Plan-lane injected config (S7): review lanes deny web tools (untrusted
# diff input + egress); all other plan lanes keep web allows byte-identical.
_plan_cfg='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"allow","websearch":"allow","shell":"deny","edit":"deny"}}}}'
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  _plan_cfg='{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny","*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow","question":"allow","webfetch":"deny","websearch":"deny","shell":"deny","edit":"deny"}}}}'
fi
# Proxy config (P2-5): non-plan lanes strip OPENCODE_CONFIG_CONTENT by
# default (_cfg_env); with the proxy on they carry the provider override
# instead, and plan lanes merge it with _plan_cfg (python3 json merge,
# disjoint top-level keys agent/provider).
_cfg_env=(-u OPENCODE_CONFIG_CONTENT)
if [ -n "${_proxy_cfg:-}" ]; then
  if [ "$AGENT" = "plan" ]; then
    _plan_cfg="$(printf '%s' "$_plan_cfg" | python3 -c 'import json,sys; a=json.load(sys.stdin); a.update(json.loads(sys.argv[1])); sys.stdout.write(json.dumps(a,separators=(",",":")))' "$_proxy_cfg")" \
      || die "EXEC_MODEL_PROXY=1 but merging the provider override into the plan config failed (python3); refusing fail-closed"
  else
    _plan_cfg="$_proxy_cfg"
  fi
  _cfg_env=(OPENCODE_CONFIG_CONTENT="$_plan_cfg")
fi
# Sandbox drop prefix (P2-6b, built once before the arms): privileged
# sudo setpriv when the target uid differs from the invoker, plain
# setpriv --keep-groups when same-uid (--clear-groups is EPERM
# unprivileged; Step-0 probe). env -i allowlist replaces the ambient
# environment (secrets never reach the child). No setsid: Step-0 proved
# TERM forwarding through timeout->sudo/setpriv->env->binary in both
# uid forms (setsid only adds fork risk). Empty when sandbox off.
_drop_prefix=(); _env_prefix=()
if [ "${_sandbox_on:-0}" = "1" ]; then
  if [ "$EXEC_SANDBOX_UID" != "$(id -u)" ]; then
    _drop_prefix=(sudo -n setpriv --reuid="$EXEC_SANDBOX_UID" --regid="$EXEC_SANDBOX_GID" --clear-groups --no-new-privs)
  else
    _drop_prefix=(setpriv --reuid="$EXEC_SANDBOX_UID" --regid="$EXEC_SANDBOX_GID" --keep-groups --no-new-privs)
  fi
  _env_prefix=(env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$MODEL_STATE" XDG_DATA_HOME="$XDG_DATA_HOME" XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CACHE_HOME="$XDG_CACHE_HOME" OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_LANE="$LANE" OPENCODE_ROLE="$OPENCODE_ROLE" OPENCODE_AGENT="$AGENT" OPENCODE_MODEL="$MODEL" OPENCODE_VARIANT="$OPENCODE_VARIANT" OPENCODE_TICKET="$TICKET" SABO_RUN_ID="$SABO_RUN_ID" OPENCODE_ORCHESTRATOR_MODEL="$OPENCODE_ORCHESTRATOR_MODEL" OPENCODE_ORCHESTRATOR_VARIANT="$OPENCODE_ORCHESTRATOR_VARIANT")
  [ -n "$_plan_cfg" ] && _env_prefix+=(OPENCODE_CONFIG_CONTENT="$_plan_cfg")
  [ -n "${LANG:-}" ] && _env_prefix+=(LANG="$LANG")
  [ -n "${LC_ALL:-}" ] && _env_prefix+=(LC_ALL="$LC_ALL")
  [ -n "${TERM:-}" ] && _env_prefix+=(TERM="$TERM")
fi
if [ "$AGENT" = "plan" ]; then
  if [ -n "$REVIEW_CAPTURE_FILE" ] && [ -n "$SPAWN_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  elif [ -n "$REVIEW_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  elif [ -n "$SPAWN_CAPTURE_FILE" ]; then
    ( OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
  else
    OPENCODE_CONFIG_CONTENT="$_plan_cfg" \
      "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
  fi
elif [ -n "$REVIEW_CAPTURE_FILE" ]; then
  ( env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$REVIEW_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
elif [ -n "$SPAWN_CAPTURE_FILE" ]; then
  ( env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" 2>"$_spawn_errtmp" | tee "$SPAWN_CAPTURE_FILE" ) {REPO_LOCK_FD}>&- || rc=$?
else
  env -u GH_TOKEN "${_cfg_env[@]}" "${_spawn_timeout[@]}" "${_drop_prefix[@]}" "${_env_prefix[@]}" env -u GH_TOKEN "$OPENCODE_BIN" "${args[@]}" {REPO_LOCK_FD}>&- || rc=$?
fi
if [ -f "$_spawn_errtmp" ]; then # replay stderr (deterministic tmp file, no procsub race); WARN-only, spawn rc preserved
  if [ -n "$SPAWN_ERR_FILE" ]; then cat "$_spawn_errtmp" | tee "$SPAWN_ERR_FILE" >&2 {REPO_LOCK_FD}>&- || echo "opencode-exec: WARN: spawn stderr replay failed; spawn rc preserved" >&2; else cat "$_spawn_errtmp" >&2 || echo "opencode-exec: WARN: spawn stderr replay failed; spawn rc preserved" >&2; fi
  if [ -n "$REVIEW_CAPTURE_FILE" ] && [ -s "$_spawn_errtmp" ]; then
    _sabo_n="$(awk '/^SABO_/ {print NR; exit}' "$REVIEW_CAPTURE_FILE" 2>/dev/null || true)"
    if [ -n "$_sabo_n" ]; then _sabo_tmp="$STATE/.review-reorder.$$"; head -n $((_sabo_n - 1)) "$REVIEW_CAPTURE_FILE" >"$_sabo_tmp" 2>/dev/null && cat "$_spawn_errtmp" >>"$_sabo_tmp" && tail -n +"$_sabo_n" "$REVIEW_CAPTURE_FILE" >>"$_sabo_tmp" && chmod 600 "$_sabo_tmp" && mv "$_sabo_tmp" "$REVIEW_CAPTURE_FILE" || { echo "opencode-exec: WARN: review stderr insert failed; spawn rc preserved" >&2; rm -f "$_sabo_tmp"; }; else cat "$_spawn_errtmp" >>"$REVIEW_CAPTURE_FILE" 2>/dev/null || echo "opencode-exec: WARN: review stderr append failed; spawn rc preserved" >&2; fi
  fi
  rm -f "$_spawn_errtmp"
fi
spawn_rc=$rc # raw spawn rc, before plan-integrity rewrite (gates session-created marker)
if [ "$LANE" = "review" ] || [ "$LANE" = "review-fallback" ]; then
  REVIEW_WIN_END="$(date +%s 2>/dev/null || printf '0')"
  case "$REVIEW_WIN_END" in ''|*[!0-9]*) REVIEW_WIN_END=0 ;; esac
fi
# Proxy stop (P2-5): kill before post-run recording; warn-only (watchdog covers missed stops).
stop_model_proxy || echo "opencode-exec: WARN: model proxy stop failed; dispatch outcome unchanged (parent-pid watchdog will reap it)" >&2
sabo_kill_run_orphans || true # PF2a primary: kill tagged leftovers NOW (before verify/commit/restore can be mutated); final sweep in write_dispatch_outcome stays as safety net
return 0
}
