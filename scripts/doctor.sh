#!/usr/bin/env bash
# Operator readiness check: verifies local harness binaries, git identity,
# workspace.conf, lane model files, core script executable bits, harness
# version pins (HARNESS_DSH_PIN / HARNESS_OPENCODE_PIN in workspace.conf),
# and unfilled template markers in root brain docs
# (placeholders: instantiated workspace FAILs, template clone WARNs;
# audit-p0 A2). Markers = bracketed FILL plus '(populate during SETUP.md:'
# guidance lines (guidance counts as unfilled only here; doctor's own
# placeholder lint stays FILL-only, guidance is lint-clean template state).
# INIT.md excluded entirely (human-owned; owner fills it). Instantiated
# iff slug differs from template 'super-agent-brain' or any uncommented
# service line in workspace.conf; shipped template conf = NOT instantiated.
# Usage: doctor.sh [--json] [--network]
#   --json     emit {"checks":[{name,status,detail}...],
#              "summary":{pass,fail,warn}} (+ jq must be on PATH, else exit 2)
#   --network  opt-in: also run scripts/executor-preflight.sh --dir <root>
#              and report its lines as checks, plus the token-scope check
#              (scripts/token-scope-check.sh --snapshot
#              ${OPENCODE_EXEC_STATE:-<root>/.opencode-exec}/token-scope.tsv;
#              TOKEN_SCOPE_CHECK_BIN overrides the writer binary;
#              TOKEN_SCOPE_SNAPSHOT_FILE overrides the snapshot path,
#              honoured identically by dispatch-guard.sh). Minimum
#              token set is {repo} (+workflow only if pushing
#              .github/workflows changes); fine-grained/App tokens have no
#              X-OAuth-Scopes header and are unverifiable -> WARN. Writer
#              exit 4 (transport/no token) maps to WARN, never FAIL.
#              Endpoint probing proper lives in
#              scripts/check-model-routing.sh (ALLOW_NETWORK=1,
#              landed S4); doctor fabricates no probes of its own.
#   Default is offline: no network calls. Token-scope reports WARN
#   'skipped (offline); run doctor.sh --network'.
# Env: DOCTOR_ROOT overrides repo root (default: parent of scripts/).
# Prints check names, versions, and statuses only; never config values
# (git identity values, slugs) or secrets.
# Routing parity is delegated: run scripts/check-model-routing.sh
# (doctor does not duplicate its logic; see routing-parity WARN below).
# Exit: 0 all checks pass/warn, 1 any FAIL, 2 usage/io error.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${DOCTOR_ROOT:-$(dirname "$SCRIPT_DIR")}"

JSON=0
NETWORK=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --json) JSON=1; shift ;;
    --network) NETWORK=1; shift ;;
    -h|--help)
      echo "usage: doctor.sh [--json] [--network]"
      echo "  --json     machine-readable object on stdout"
      echo "  --network  opt-in: also run executor-preflight.sh --dir <root>"
      exit 0 ;;
    --*) echo "doctor: unknown flag: $1" >&2; exit 2 ;;
    *) echo "doctor: unexpected argument: $1" >&2; exit 2 ;;
  esac
done

if [ "$JSON" -eq 1 ] && ! command -v jq >/dev/null 2>&1; then
  echo "doctor: --json requires jq on PATH" >&2
  exit 2
fi
if [ ! -d "$ROOT" ]; then
  echo "doctor: no such root directory: $ROOT" >&2
  exit 2
fi

# conf_value from house lib (side-effect free function definitions only).
if [ -r "$SCRIPT_DIR/conf-lib.sh" ]; then
  # shellcheck source=conf-lib.sh
  # shellcheck disable=SC1091
  . "$SCRIPT_DIR/conf-lib.sh"
fi
if [ -r "$SCRIPT_DIR/pr-gate.sh" ]; then
  # shellcheck source=pr-gate.sh
  . "$SCRIPT_DIR/pr-gate.sh"
fi

NAMES=()
STATUSES=()
DETAILS=()
PASS_N=0
FAIL_N=0
WARN_N=0

add_check() { # <status PASS|FAIL|WARN> <name> <detail>
  STATUSES+=("$1")
  NAMES+=("$2")
  DETAILS+=("$3")
  case "$1" in
    PASS) PASS_N=$((PASS_N + 1)) ;;
    FAIL) FAIL_N=$((FAIL_N + 1)) ;;
    WARN) WARN_N=$((WARN_N + 1)) ;;
  esac
}

# --- Binaries on PATH; prefer first version-like (digit) line. ---
declare -A BINVER=()
for bin in dsh opencode git jq rg shellcheck python3 gh; do
  if command -v "$bin" >/dev/null 2>&1; then
    ver=""
    first_line=""
    while IFS= read -r vline || [ -n "$vline" ]; do
      [ -n "$first_line" ] || first_line="$vline"
      case "$vline" in
        *[0-9]*) ver="$vline"; break ;;
      esac
    done < <("$bin" --version 2>&1 || true)
    [ -n "$ver" ] || ver="$first_line"
    [ -n "$ver" ] || ver="(no version output)"
    BINVER["$bin"]="$ver"
    add_check PASS "binary-$bin" "$ver"
  else
    BINVER["$bin"]=""
    add_check FAIL "binary-$bin" "not found on PATH"
  fi
done

# --- Tiered runtime deps (sonnet-phase1 S3; R2 drops free from the
# required tier, final review drops it entirely): flock/pgrep are
# required by the pump/wrapper (FAIL when absent);
# supervisorctl/setsid/curl are used opportunistically (WARN when
# absent); timeout is tiered separately below (FAIL while
# EXEC_TIMEOUT_SEC enabled incl. the 3600 default, WARN when explicitly
# 0, PASS when present); gitleaks is REQUIRED fail-closed for scripted-commit
# scanner 2 (audit-fixes S1, FAIL tier with flock/pgrep). Presence
# only — no --version probe beyond the core list above. ---
for bin in flock pgrep gitleaks; do
  if command -v "$bin" >/dev/null 2>&1; then
    add_check PASS "binary-$bin" "found on PATH"
  else
    add_check FAIL "binary-$bin" "not found on PATH (required)"
  fi
done
for bin in supervisorctl setsid curl; do
  if command -v "$bin" >/dev/null 2>&1; then
    add_check PASS "binary-$bin" "found on PATH"
  else
    add_check WARN "binary-$bin" "not found on PATH (optional)"
  fi
done
# timeout (sonnet-audit S5): required while EXEC_TIMEOUT_SEC is enabled
# (resolved platform conf value; empty/absent resolves to the 3600
# default, i.e. enabled); WARN-only when explicitly 0 disables it.
if command -v timeout >/dev/null 2>&1; then
  add_check PASS "binary-timeout" "found on PATH"
else
  _exec_timeout=""
  if command -v conf_value >/dev/null 2>&1; then
    _exec_timeout="$(conf_value "$ROOT/scripts/workspace.conf" EXEC_TIMEOUT_SEC)"
  fi
  if [ "$_exec_timeout" = "0" ]; then
    add_check WARN "binary-timeout" "absent but EXEC_TIMEOUT_SEC=0 disables spawn timeout"
  else
    add_check FAIL "binary-timeout" "not found on PATH (required while EXEC_TIMEOUT_SEC enabled; install coreutils timeout or set EXEC_TIMEOUT_SEC=0)"
  fi
fi

# --- Git identity configured (values never printed). ---
for key in user.name user.email; do
  if ! command -v git >/dev/null 2>&1; then
    add_check FAIL "git-$key" "git missing; cannot read $key"
  else
    val="$(git -C "$ROOT" config --get "$key" 2>/dev/null || true)"
    if [ -n "$val" ]; then
      add_check PASS "git-$key" "configured"
    else
      add_check FAIL "git-$key" "not configured: git config $key"
    fi
  fi
done

# --- Pre-push gate activation (.githooks/pre-push via core.hooksPath). ---
if ! command -v git >/dev/null 2>&1; then
  add_check WARN "prepush-hook" "git missing; cannot verify core.hooksPath"
else
  _hp="$(git -C "$ROOT" config --get core.hooksPath 2>/dev/null || true)"
  case "$_hp" in
    "$ROOT/.githooks"|".githooks") add_check PASS "prepush-hook" "core.hooksPath=$_hp (direct main pushes gated locally)" ;;
    "") add_check WARN "prepush-hook" "core.hooksPath unset: direct main pushes ungated; run scripts/init.sh or git config core.hooksPath .githooks" ;;
    *) add_check FAIL "prepush-hook" "core.hooksPath=$_hp (want $ROOT/.githooks)" ;;
  esac
  unset _hp
fi

# --- workspace.conf exists and parses (WORKSPACE_SLUG via conf_value). ---
CONF_FILE="$ROOT/scripts/workspace.conf"
if [ ! -f "$CONF_FILE" ]; then
  add_check FAIL "workspace-conf" "missing: scripts/workspace.conf"
elif ! command -v conf_value >/dev/null 2>&1; then
  add_check FAIL "workspace-conf" "conf-lib.sh conf_value unavailable"
else
  slug="$(conf_value "$CONF_FILE" WORKSPACE_SLUG || true)"
  if [ -n "$slug" ]; then
    add_check PASS "workspace-conf" "exists; WORKSPACE_SLUG configured"
  else
    add_check FAIL "workspace-conf" "WORKSPACE_SLUG empty/missing in scripts/workspace.conf"
  fi
fi

# --- Owner approver configured (audit-fixes S2/U1): resolved via
# conf_value_local (gitignored workspace.local.conf first, tracked
# workspace.conf fallback); FAIL when unresolved anywhere. ---
if command -v conf_value_local >/dev/null 2>&1; then
  _approver_local="$(conf_value "$ROOT/scripts/workspace.local.conf" OWNER_CONFIRM_USER)"
  _approver="$(conf_value_local "$ROOT/scripts/workspace.conf" OWNER_CONFIRM_USER)"
  if [ -z "$_approver" ]; then
    add_check FAIL "approver-owner" "unresolved: set via init --owner-confirm-user <login> (writes gitignored scripts/workspace.local.conf) or tracked OWNER_CONFIRM_USER in scripts/workspace.conf"
  elif [ -n "$_approver_local" ]; then
    add_check PASS "approver-owner" "resolved from scripts/workspace.local.conf"
  else
    add_check PASS "approver-owner" "resolved from scripts/workspace.conf"
  fi
else
  add_check FAIL "approver-owner" "conf-lib.sh conf_value_local unavailable"
fi

# --- Sandbox executor user (sonnet-audit-2 P2-6a): EXEC_SANDBOX_USER
# nonempty -> user resolves + sudo setpriv drop probe + runtime root;
# unset -> single WARN (isolation off). Offline-safe local probes. ---
_sb_user=""
if command -v conf_value >/dev/null 2>&1 && [ -f "$CONF_FILE" ]; then
  _sb_user="$(conf_value "$CONF_FILE" EXEC_SANDBOX_USER)"
fi
if [ -z "$_sb_user" ]; then
  add_check WARN "sandbox-user" "unset: executor children run as invoker uid (isolation off; set EXEC_SANDBOX_USER=sabo-exec + EXEC_MODEL_PROXY=1 after exec-user-setup.sh)"
  if [ "$(conf_value "$CONF_FILE" EXEC_EGRESS_FIREWALL)" = "1" ]; then
    add_check FAIL "egress-firewall" "EXEC_EGRESS_FIREWALL=1 requires EXEC_SANDBOX_USER set (egress rules are per-user); set EXEC_SANDBOX_USER or unset EXEC_EGRESS_FIREWALL"
  fi
else
  _sb_egress="$(conf_value "$CONF_FILE" EXEC_EGRESS_FIREWALL)"
  if [ "$_sb_egress" = "1" ]; then
    _sb_uid2="$(id -u "$_sb_user" 2>/dev/null || true)"
    _sb_present=""
    if [ -n "$_sb_uid2" ] && command -v iptables >/dev/null 2>&1; then
      if iptables -C OUTPUT -j SABO-EGRESS >/dev/null 2>&1 || sudo -n iptables -C OUTPUT -j SABO-EGRESS >/dev/null 2>&1; then
        _sb_lst="$(iptables -S SABO-EGRESS 2>/dev/null || sudo -n iptables -S SABO-EGRESS 2>/dev/null || true)"
        printf '%s\n' "$_sb_lst" | grep -qE -- "--uid-owner ${_sb_uid2}([[:space:]]|$).*-j DROP" && _sb_present="yes"
      fi
    elif [ -n "$_sb_uid2" ] && command -v nft >/dev/null 2>&1; then
      _sb_lst="$(nft list table inet sabo_egress 2>/dev/null || sudo -n nft list table inet sabo_egress 2>/dev/null || true)"
      printf '%s\n' "$_sb_lst" | grep -qE -- "skuid ${_sb_uid2}([[:space:]]|,|\\)|$).*drop" && _sb_present="yes"
    fi
    if [ "$_sb_present" = "yes" ]; then
      add_check PASS "egress-firewall" "per-user egress rule present for $_sb_user"
    else
      add_check FAIL "egress-firewall" "EXEC_EGRESS_FIREWALL=1 but no egress rule for $_sb_user (or firewall tooling missing); run scripts/exec-user-setup.sh --egress"
    fi
  else
    add_check WARN "egress-firewall" "off: dropped children can reach network directly; enable EXEC_EGRESS_FIREWALL=1 after provisioning (scripts/exec-user-setup.sh --egress)"
  fi
  _sb_proxy="$(conf_value "$CONF_FILE" EXEC_MODEL_PROXY)"
  if [ "$_sb_proxy" = "1" ]; then
    add_check PASS "sandbox-proxy-required" "EXEC_MODEL_PROXY=1 satisfies the sandbox key requirement"
  else
    add_check FAIL "sandbox-proxy-required" "EXEC_SANDBOX_USER=$_sb_user set but EXEC_MODEL_PROXY='${_sb_proxy:-unset}' (must be 1: sandboxed children must not see real provider keys); set EXEC_MODEL_PROXY=1 in scripts/workspace.conf or unset EXEC_SANDBOX_USER"
  fi
  _sb_uid="$(id -u "$_sb_user" 2>/dev/null || true)"
  if [ -n "$_sb_uid" ]; then
    add_check PASS "sandbox-user" "user $_sb_user resolves (uid $_sb_uid)"
    _sb_gid="$(id -g "$_sb_user" 2>/dev/null || true)"
    _sb_id_bin="/usr/bin/id"
    [ -x "$_sb_id_bin" ] || _sb_id_bin="$(command -v id || true)"
    _sb_probe=""
    if [ -n "$_sb_gid" ]; then
      if command -v timeout >/dev/null 2>&1; then
        _sb_probe="$(timeout 10 sudo -n setpriv --reuid="$_sb_uid" --regid="$_sb_gid" --clear-groups --no-new-privs "$_sb_id_bin" -u 2>/dev/null || true)"
      else
        _sb_probe="$(sudo -n setpriv --reuid="$_sb_uid" --regid="$_sb_gid" --clear-groups --no-new-privs "$_sb_id_bin" -u 2>/dev/null || true)"
      fi
    fi
    if [ "$_sb_probe" = "$_sb_uid" ]; then
      add_check PASS "sandbox-drop-probe" "sudo setpriv drop to $_sb_user verified"
    else
      add_check FAIL "sandbox-drop-probe" "cannot verify sudo setpriv drop to $_sb_user; run scripts/exec-user-setup.sh and grant passwordless sudo for setpriv"
    fi
  else
    add_check FAIL "sandbox-user" "user $_sb_user not found; run scripts/exec-user-setup.sh"
  fi
  _sb_root="$(conf_value "$CONF_FILE" EXEC_RUNTIME_ROOT)"
  [ -n "$_sb_root" ] || _sb_root="$ROOT/.opencode-exec-sessions"
  if [ -d "$_sb_root" ]; then
    _sb_mode="$(stat -c %a "$_sb_root" 2>/dev/null || true)"
    if [ "$_sb_mode" != "2770" ]; then
      add_check FAIL "sandbox-runtime-root" "mode ${_sb_mode:-unknown} (want 2770 setgid group-writable); run scripts/exec-user-setup.sh"
    elif [ ! -x "$_sb_root" ] || [ ! -w "$_sb_root" ]; then
      add_check FAIL "sandbox-runtime-root" "not traversable/writable by invoker (sabo-exec group not active?); activate with 'sg sabo-exec' or re-login after scripts/exec-user-setup.sh"
    else
      add_check PASS "sandbox-runtime-root" "exists (group $(stat -c %G "$_sb_root" 2>/dev/null || echo unknown))"
    fi
  else
    add_check WARN "sandbox-runtime-root" "missing: $_sb_root (created by scripts/exec-user-setup.sh)"
  fi
fi

# --- Placeholders (audit-p0 A2): an instantiated workspace must not pass
# while template markers remain in root *.md; a template
# clone WARNs. Excluded: CHANGELOG.md (historical record), INIT.md
# (human-owned; owner fills it — never scanned here). Markers: bracketed
# FILL plus '(populate during SETUP.md:' guidance lines (guidance = unfilled
# only for doctor; lint R4 stays FILL-only — see header). Instantiated iff
# (a) any uncommented service line in workspace.conf (non-comment,
# non-blank, contains '|'), or (b) slug value differs from the shipped
# template slug 'super-agent-brain' (commented template slug alone is
# NOT instantiation). ---
ph_pat='['"FILL"
ph_guide_pat='(populate during SETUP.md:'
ph_instantiated=0
if [ -f "$CONF_FILE" ]; then
  ph_slug=""
  if command -v conf_value >/dev/null 2>&1; then
    ph_slug="$(conf_value "$CONF_FILE" WORKSPACE_SLUG || true)"
  fi
  if [ -n "$ph_slug" ] && [ "$ph_slug" != "super-agent-brain" ]; then
    ph_instantiated=1
  fi
  if [ "$ph_instantiated" -eq 0 ]; then
    while IFS= read -r ph_line || [ -n "$ph_line" ]; do
      case "$ph_line" in
        ''|'#'*) continue ;;
        *'|'*) ph_instantiated=1 ;;
      esac
    done <"$CONF_FILE"
  fi
fi
ph_files=""
ph_count=0
ph_scan() { # <file>
  local pf="$1" ph_c="" ph_g=""
  ph_c="$(grep -cF -- "$ph_pat" "$pf" 2>/dev/null || true)"
  ph_g="$(grep -cF -- "$ph_guide_pat" "$pf" 2>/dev/null || true)"
  case "$ph_c" in ''|*[!0-9]*) ph_c=0 ;; esac
  case "$ph_g" in ''|*[!0-9]*) ph_g=0 ;; esac
  ph_c=$((ph_c + ph_g))
  if [ "$ph_c" -gt 0 ]; then
    ph_count=$((ph_count + ph_c))
    ph_files="${ph_files:+$ph_files, }${pf#"$ROOT"/}"
  fi
}
for pf in "$ROOT"/*.md; do
  [ -e "$pf" ] || continue
  case "$(basename "$pf")" in CHANGELOG.md|INIT.md) continue ;; esac
  ph_scan "$pf"
done
if [ "$ph_count" -gt 0 ]; then
  if [ "$ph_instantiated" -eq 1 ]; then
    add_check FAIL "placeholders" "unfilled FILL/guidance markers ($ph_count) in: $ph_files"
  else
    add_check WARN "placeholders" "template state: $ph_count unfilled FILL/guidance marker(s) in: $ph_files"
  fi
else
  add_check PASS "placeholders" "no unfilled FILL/guidance markers in root brain docs (INIT.md excluded: human-owned)"
fi

# --- Lane model files exist. ---
lane_count=0
for f in "$ROOT"/opencode/models/*.json; do
  [ -e "$f" ] || continue
  lane_count=$((lane_count + 1))
done
if [ "$lane_count" -gt 0 ]; then
  add_check PASS "opencode-models" "$lane_count lane file(s) in opencode/models/*.json"
else
  add_check FAIL "opencode-models" "no lane files: opencode/models/*.json"
fi

# --- Core entry scripts executable. ---
for s in run-tests.sh dispatch-guard.sh opencode-exec.sh doctor.sh; do
  if [ -x "$ROOT/scripts/$s" ]; then
    add_check PASS "exec-scripts/$s" "executable"
  elif [ -e "$ROOT/scripts/$s" ]; then
    add_check FAIL "exec-scripts/$s" "not executable: scripts/$s"
  else
    add_check FAIL "exec-scripts/$s" "missing: scripts/$s"
  fi
done

# --- Routing parity delegated (not duplicated here). ---
add_check WARN "routing-parity" "delegated: run scripts/check-model-routing.sh"

# --- Harness version pins: set+match PASS, set+mismatch FAIL, unset WARN. ---
check_pin() { # <binary> <pin-key> <check-name>
  local bin="$1" key="$2" name="$3" pin="" ver=""
  if [ -f "$CONF_FILE" ] && command -v conf_value >/dev/null 2>&1; then
    pin="$(conf_value "$CONF_FILE" "$key" || true)"
  fi
  if [ -z "$pin" ]; then
    add_check WARN "$name" "$key unset/empty (template clone expected)"
    return 0
  fi
  ver="${BINVER[$bin]:-}"
  if [ -z "$ver" ]; then
    add_check FAIL "$name" "$key=$pin set but $bin missing on PATH"
  else
    case "$ver" in
      *"$pin"*) add_check PASS "$name" "$bin --version contains pin $pin: $ver" ;;
      *) add_check FAIL "$name" "$bin --version '$ver' does not contain pin $pin ($key)" ;;
    esac
  fi
}
check_pin dsh HARNESS_DSH_PIN harness-pin-dsh
check_pin opencode HARNESS_OPENCODE_PIN harness-pin-opencode

# --- opencode v2 flag check (v1 step 5, E6): the wrapper spawns
# `opencode run --standalone` (@opencode/cli v2+); FAIL whenever
# `opencode run --help` lacks --standalone, regardless of the pin
# (a pin-unset clone still WARNs on harness-pin-opencode above, but a
# missing flag is a hard FAIL: the installed binary cannot run the
# wrapper's spawn shape at all). ---
if command -v opencode >/dev/null 2>&1; then
  _oc_help="$(opencode run --help 2>&1 || true)"
  case "$_oc_help" in
    *--standalone*) add_check PASS "harness-opencode-standalone" "opencode run --help lists --standalone" ;;
    *) add_check FAIL "harness-opencode-standalone" "opencode run --help lacks --standalone (wrapper needs v2 flags; install @opencode/cli v2+)" ;;
  esac
  unset _oc_help
else
  add_check FAIL "harness-opencode-standalone" "opencode missing on PATH; cannot verify --standalone (install @opencode/cli v2+)"
fi

# --- Secret registry encryption (audit-p0 B1, offline only, no crypto). ---
# Mirrors secret-registry.sh mode selection: both files present -> FAIL
# naming both (plaintext would be ignored forever); secrets.tsv.enc
# present alone -> encrypted (keyfile must exist); plaintext without
# .enc -> WARN naming the encrypt migration command. Keyfile path mirrors secret-registry.sh:
# ${XDG_CONFIG_HOME:-$HOME/.config}/<slug>/registry.key, slug via conf-lib
# workspace_slug (WORKSPACE_SLUG env wins, like gh-agent.env resolution).
sr_state="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
sr_slug="${WORKSPACE_SLUG:-}"
if [ -z "$sr_slug" ] && command -v workspace_slug >/dev/null 2>&1; then
  sr_slug="$(workspace_slug "$ROOT" 2>/dev/null || true)"
fi
sr_key="${XDG_CONFIG_HOME:-$HOME/.config}/$sr_slug/registry.key"
if [ -f "$sr_state/secrets.tsv.enc" ] && [ -f "$sr_state/secrets.tsv" ]; then
  add_check FAIL "secret-registry" "both plaintext and encrypted registry exist: $sr_state/secrets.tsv and $sr_state/secrets.tsv.enc; verify .enc decrypts (redact smoke list) then rm plaintext manually"
elif [ -f "$sr_state/secrets.tsv.enc" ]; then
  if [ -n "$sr_slug" ] && [ -f "$sr_key" ]; then
    add_check PASS "secret-registry" "encrypted registry present (secrets.tsv.enc); keyfile present"
  else
    add_check WARN "secret-registry" "encrypted registry present but keyfile missing: $sr_key (operator action: create it 0600, see secret-registry.sh encrypt)"
  fi
elif [ -f "$sr_state/secrets.tsv" ]; then
  add_check WARN "secret-registry" "plaintext secrets.tsv present without .enc; run scripts/secret-registry.sh encrypt"
else
  add_check PASS "secret-registry" "no secret registry present"
fi

# --- Opt-in network: executor-preflight lines become checks. ---
if [ "$NETWORK" -eq 1 ]; then
  preflight="$ROOT/scripts/executor-preflight.sh"
  if [ -f "$preflight" ]; then
    pf_rc=0
    pf_out="$(bash "$preflight" --dir "$ROOT" 2>&1)" || pf_rc=$?
    pf_seen=0
    while IFS= read -r line; do
      case "$line" in
        *": PASS: "*)
          pf_seen=1
          add_check PASS "preflight:${line#*": PASS: "}" "via executor-preflight.sh"
          ;;
        *": FAIL: "*)
          pf_seen=1
          add_check FAIL "preflight:${line#*": FAIL: "}" "via executor-preflight.sh"
          ;;
      esac
    done <<EOF
$pf_out
EOF
    if [ "$pf_rc" -ne 0 ]; then
      add_check FAIL "network-preflight" "executor-preflight.sh failed (exit $pf_rc)"
    elif [ "$pf_seen" -eq 0 ]; then
      add_check PASS "network-preflight" "executor-preflight.sh passed (no parseable lines)"
    fi
  else
    add_check FAIL "network-preflight" "missing: scripts/executor-preflight.sh"
  fi

  # Token-scope verdict via the writer script (audit-p0 G4): the writer
  # makes the one network call and atomically caches the verdict snapshot
  # that dispatch-guard.sh later reads (read-only). Map its outcome:
  # exit 0 -> PASS/WARN from the snapshot row, exit 1 -> FAIL from the
  # snapshot row, exit 4 (transport/no token/write) -> WARN unavailable,
  # never FAIL on transport.
  token_bin="${TOKEN_SCOPE_CHECK_BIN:-$ROOT/scripts/token-scope-check.sh}"
  token_state="${OPENCODE_EXEC_STATE:-$ROOT/.opencode-exec}"
  token_snap="${TOKEN_SCOPE_SNAPSHOT_FILE:-$token_state/token-scope.tsv}"
  token_snap_dir="$(dirname "$token_snap")"
  if [ ! -f "$token_bin" ]; then
    add_check WARN "token-scope" "token-scope check unavailable: missing writer $token_bin"
  elif ! mkdir -p "$token_snap_dir" 2>/dev/null; then
    add_check WARN "token-scope" "token-scope check unavailable: cannot create state dir $token_snap_dir"
  else
    ts_rc=0
    ts_out="$(bash "$token_bin" --snapshot "$token_snap" 2>&1)" || ts_rc=$?
    ts_row=""
    if [ -r "$token_snap" ]; then
      ts_row="$(awk -F'\t' '/^#/ { next } $1 == "ts_epoch" { next } NF >= 4 { print $2 "\t" $3 "\t" $4; exit }' "$token_snap" 2>/dev/null || true)"
    fi
    ts_verdict="${ts_row%%	*}"
    case "$ts_verdict" in
      PASS|WARN)
        if [ "$ts_rc" -eq 0 ]; then
          add_check "$ts_verdict" "token-scope" "verdict=$ts_row"
        else
          add_check WARN "token-scope" "token-scope check unavailable: writer exit $ts_rc (${ts_out%%$'\n'*})"
        fi
        ;;
      FAIL)
        if [ "$ts_rc" -eq 1 ]; then
          add_check FAIL "token-scope" "verdict=$ts_row"
        else
          add_check WARN "token-scope" "token-scope check unavailable: writer exit $ts_rc (${ts_out%%$'\n'*})"
        fi
        ;;
      *)
        ts_reason="${ts_out%%$'\n'*}"
        [ -n "$ts_reason" ] || ts_reason="writer exit $ts_rc with no verdict snapshot"
        add_check WARN "token-scope" "token-scope check unavailable: $ts_reason"
        ;;
    esac
  fi

  # Default-branch ruleset (sonnet-audit S6): WARN-only here (merge-time
  # refusal lives in pr-merge.sh). Needs gh api; never FAILs doctor.
  _ruleset_repo="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
  _ruleset_repo="${_ruleset_repo%.git}"
  _ruleset_repo="${_ruleset_repo%/}"
  case "$_ruleset_repo" in
    *://*) _ruleset_repo="${_ruleset_repo#*://*/}" ;;
    *@*:*) _ruleset_repo="${_ruleset_repo##*:}" ;;
  esac
  if ! declare -F prgate_ruleset_covers >/dev/null 2>&1; then
    add_check WARN "ruleset-default-branch" "pr-gate.sh helpers unavailable; cannot verify"
  elif [ -z "$_ruleset_repo" ]; then
    add_check WARN "ruleset-default-branch" "cannot determine origin repo; skipped"
  else
    _ddb="$(prgate_default_branch "$_ruleset_repo" 2>/dev/null || true)"
    if [ -z "$_ddb" ]; then
      add_check WARN "ruleset-default-branch" "cannot detect default branch for $_ruleset_repo (gh api + origin/HEAD unavailable); unverifiable"
    elif prgate_ruleset_covers "$_ruleset_repo" "$_ddb" "$_ddb"; then
      add_check PASS "ruleset-default-branch" "active ruleset covers default branch $_ddb"
    else
      add_check WARN "ruleset-default-branch" "no active ruleset covers default branch $_ddb (run the init.sh ruleset offer once as owner; GitHub Free cannot enforce rulesets on private repos)"
    fi
  fi
else
  add_check WARN "token-scope" "skipped (offline); run doctor.sh --network"
  add_check WARN "ruleset-default-branch" "skipped offline (run doctor.sh --network)"
fi

# --- Emit: human table (default) or JSON object. ---
json_escape() {
  local s="$1"
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/ }
  s=${s//$'\t'/ }
  s=${s//$'\r'/ }
  printf '%s' "$s"
}

if [ "$JSON" -eq 1 ]; then
  printf '{"checks":['
  sep=""
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    printf '%s{"name":"%s","status":"%s","detail":"%s"}' \
      "$sep" "$(json_escape "${NAMES[$i]}")" \
      "$(json_escape "${STATUSES[$i]}")" "$(json_escape "${DETAILS[$i]}")"
    sep=","
    i=$((i + 1))
  done
  printf '],"summary":{"pass":%s,"fail":%s,"warn":%s}}\n' "$PASS_N" "$FAIL_N" "$WARN_N"
else
  printf '%-6s %-36s %s\n' "STATUS" "CHECK" "DETAIL"
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    printf '%-6s %-36s %s\n' "${STATUSES[$i]}" "${NAMES[$i]}" "${DETAILS[$i]}"
    i=$((i + 1))
  done
  printf 'doctor: %s pass, %s fail, %s warn\n' "$PASS_N" "$FAIL_N" "$WARN_N"
fi

if [ "$FAIL_N" -gt 0 ]; then
  exit 1
fi
exit 0
