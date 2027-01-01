#!/usr/bin/env bash
# Operator readiness check: verifies local harness binaries, git identity,
# workspace.conf, lane model files, core script executable bits, skill-index
# drift (generate-skill-index.sh --check), harness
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
#              and report its lines as checks (step 8a). Endpoint probing proper lives in
#              scripts/check-model-routing.sh (ALLOW_NETWORK=1,
#              landed S4); doctor fabricates no probes of its own.
#   Default is offline: no network calls.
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

# --- Tiered runtime deps (sonnet-phase1 S3; R2 drops free from the
# required tier, final review drops it entirely): flock/pgrep are
# required by the pump/wrapper (FAIL when absent);
# supervisorctl/setsid/curl are used opportunistically (WARN when
# absent); timeout is tiered separately below (FAIL while
# EXEC_TIMEOUT_SEC enabled incl. the 3600 default, WARN when explicitly
# 0, PASS when present); gitleaks is REQUIRED fail-closed for the runner
# scanner (audit-fixes S1, FAIL tier with flock/pgrep). Presence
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
    "") add_check WARN "prepush-hook" "core.hooksPath unset: direct main pushes ungated; run sabo init or git config core.hooksPath .githooks" ;;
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
for s in run-tests.sh doctor.sh sabo check-brief-secrets.sh quota-meter.sh secret-registry.sh; do
  if [ -x "$ROOT/scripts/$s" ]; then
    add_check PASS "exec-scripts/$s" "executable"
  elif [ -e "$ROOT/scripts/$s" ]; then
    add_check FAIL "exec-scripts/$s" "not executable: scripts/$s"
  else
    add_check FAIL "exec-scripts/$s" "missing: scripts/$s"
  fi
done

# --- Skill-index drift: local rows of .agents/SKILL_DIRECTORY.md and the
# SKILL_SOURCES.md Trigger registry must equal generate-skill-index.sh
# output (--check; missing rows count as drift). Remote/curated rows are
# not compared (the generator leaves them untouched). No .agents/skills
# dir at all (minimal fixture root) -> WARN skip; present but generator
# or indexes missing/malformed -> FAIL. ---
skill_gen="$ROOT/scripts/generate-skill-index.sh"
if [ ! -f "$skill_gen" ]; then
  skill_gen="$SCRIPT_DIR/generate-skill-index.sh"
fi
if [ ! -d "$ROOT/.agents/skills" ]; then
  add_check WARN "skill-index" "skipped: no .agents/skills directory (minimal root)"
elif [ ! -f "$skill_gen" ]; then
  add_check FAIL "skill-index" "missing: scripts/generate-skill-index.sh"
else
  skill_rc=0
  skill_out="$(bash "$skill_gen" --root "$ROOT" --check 2>&1)" || skill_rc=$?
  skill_detail="${skill_out//$'\n'/; }"
  if [ "$skill_rc" -eq 0 ]; then
    add_check PASS "skill-index" "local skill rows match generator (SKILL_DIRECTORY.md + SKILL_SOURCES.md trigger registry)"
  elif [ "$skill_rc" -eq 1 ]; then
    add_check FAIL "skill-index" "drift (${skill_detail}); run bash scripts/generate-skill-index.sh"
  else
    add_check FAIL "skill-index" "generator failed (exit $skill_rc): ${skill_detail}; run bash scripts/generate-skill-index.sh"
  fi
  unset skill_rc skill_out skill_detail
fi
unset skill_gen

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
# workspace_slug (WORKSPACE_SLUG env wins).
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

  # Default-branch ruleset (sonnet-audit S6): WARN-only informational (step 8a E7: not a merge blocker). Needs gh api; never FAILs doctor.
  _ruleset_repo="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
  _ruleset_repo="${_ruleset_repo%.git}"
  _ruleset_repo="${_ruleset_repo%/}"
  case "$_ruleset_repo" in
    *://*) _ruleset_repo="${_ruleset_repo#*://*/}" ;;
    *@*:*) _ruleset_repo="${_ruleset_repo##*:}" ;;
  esac
  # Wave-3 deleted the bash merge-gate helpers; ruleset verification is
  # owner-side now. WARN-only informational, never FAILs doctor.
  add_check WARN "ruleset-default-branch" "not verified by doctor (set up a protect-main ruleset as repo owner; GitHub Free cannot enforce rulesets on private repos)"
else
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
