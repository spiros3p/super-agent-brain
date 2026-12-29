#!/usr/bin/env bash
# Operator readiness check: verifies local harness binaries, git identity,
# workspace.conf, lane model files, core script executable bits, harness
# version pins (HARNESS_DSH_PIN / HARNESS_OPENCODE_PIN in workspace.conf),
# and unfilled template markers in root brain docs
# (placeholders: instantiated workspace FAILs, template clone WARNs;
# audit-p0 A2). Markers = bracketed FILL plus '(populate during SETUP.md:'
# guidance lines (guidance counts as unfilled only here; check-residue
# lint R4 stays FILL-only, guidance is lint-clean template state).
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

# --- Tiered runtime deps (sonnet-phase1 S3): flock/pgrep/free are
# required by the pump/wrapper (FAIL when absent); supervisorctl/setsid/
# gitleaks/curl are used opportunistically (WARN when absent). Presence
# only — no --version probe beyond the core list above. ---
for bin in flock pgrep free; do
  if command -v "$bin" >/dev/null 2>&1; then
    add_check PASS "binary-$bin" "found on PATH"
  else
    add_check FAIL "binary-$bin" "not found on PATH (required)"
  fi
done
for bin in supervisorctl setsid gitleaks curl; do
  if command -v "$bin" >/dev/null 2>&1; then
    add_check PASS "binary-$bin" "found on PATH"
  else
    add_check WARN "binary-$bin" "not found on PATH (optional)"
  fi
done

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

# --- Runner URL scheme (offline, audit-p0 final review F6). ---
# Only when OPENCODE_RUNNER_URL is set (unset/empty = no check, no noise).
# Loopback definition kept visibly aligned with the remote gate in
# scripts/remote-opencode-exec.sh validate_runner_url(): loopback hosts
# are exactly 127.0.0.1, localhost, ::1 (NOT 0.0.0.0, which counts as
# non-loopback); non-loopback requires https unless
# OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1 (exact).
if [ -n "${OPENCODE_RUNNER_URL:-}" ]; then
  runner_url="$OPENCODE_RUNNER_URL"
  r_scheme="" r_rest="" r_authority="" r_hostport="" r_host=""
  r_malformed=0
  case "$runner_url" in
    ''|*' '*|*$'\t'*|*$'\n'*|*://) r_malformed=1 ;;
  esac
  if [ "$r_malformed" -eq 0 ]; then
    case "$runner_url" in
      *://*) ;;
      *) r_malformed=1 ;;
    esac
  fi
  if [ "$r_malformed" -eq 0 ]; then
    r_scheme="${runner_url%%://*}"
    r_rest="${runner_url#*://}"
    case "$r_scheme" in
      [A-Za-z]*[!A-Za-z0-9+.-]*|[!A-Za-z]*) r_malformed=1 ;;
    esac
    [ -n "$r_rest" ] || r_malformed=1
  fi
  if [ "$r_malformed" -eq 0 ]; then
    r_authority="${r_rest%%/*}"
    r_authority="${r_authority%%\?*}"
    r_authority="${r_authority%%#*}"
    [ -n "$r_authority" ] || r_malformed=1
  fi
  if [ "$r_malformed" -eq 0 ]; then
    case "$r_authority" in
      *@*) r_hostport="${r_authority##*@}" ;;
      *) r_hostport="$r_authority" ;;
    esac
    [ -n "$r_hostport" ] || r_malformed=1
  fi
  if [ "$r_malformed" -eq 0 ]; then
    case "$r_hostport" in
      \[*\]*)
        r_host="${r_hostport#\[}"
        r_host="${r_host%%\]*}"
        r_after="${r_hostport#*\]}"
        case "$r_after" in
          "") ;;
          :*)
            case "${r_after#:}" in
              ''|*[!0-9]*) r_malformed=1 ;;
            esac
            ;;
          *) r_malformed=1 ;;
        esac
        ;;
      \[*) r_malformed=1 ;;
      *:*)
        r_host="${r_hostport%%:*}"
        case "${r_hostport#*:}" in
          ''|*[!0-9]*) r_malformed=1 ;;
        esac
        ;;
      *) r_host="$r_hostport" ;;
    esac
  fi
  if [ "$r_malformed" -eq 0 ]; then
    [ -n "$r_host" ] || r_malformed=1
    case "$r_host" in
      *[!A-Za-z0-9.:_-]*) r_malformed=1 ;;
    esac
  fi
  r_scheme_lc="${r_scheme,,}"
  r_host_lc="${r_host,,}"
  case "$r_scheme_lc" in
    http|https) ;;
    *) [ "$r_malformed" -eq 0 ] && r_malformed=1 ;;
  esac
  if [ "$r_malformed" -eq 1 ]; then
    add_check WARN "runner-url-scheme" "malformed OPENCODE_RUNNER_URL (need scheme://host[:port], e.g. https://runner.example:4096 or http://127.0.0.1:4096)"
  else
    case "$r_host_lc" in
      127.0.0.1|localhost|::1)
        add_check PASS "runner-url-scheme" "loopback runner URL ($r_scheme_lc)"
        ;;
      *)
        case "$r_scheme_lc" in
          https)
            add_check PASS "runner-url-scheme" "https runner URL for non-loopback host"
            ;;
          http)
            r_allow="${OPENCODE_RUNNER_ALLOW_INSECURE_HTTP:-}"
            if [ "$r_allow" = "1" ]; then
              add_check PASS "runner-url-scheme" "insecure http runner URL allowed by OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1 (credentials may be exposed in cleartext)"
            else
              add_check WARN "runner-url-scheme" "non-loopback http runner URL: https required (set OPENCODE_RUNNER_ALLOW_INSECURE_HTTP=1 to opt in; credentials may be exposed over http)"
            fi
            ;;
        esac
        ;;
    esac
  fi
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
else
  add_check WARN "token-scope" "skipped (offline); run doctor.sh --network"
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
