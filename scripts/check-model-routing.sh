#!/usr/bin/env bash
# Validate model routing files for both seats. Fails on stale effort values,
# illegal lanes, or a same-family default reviewer.
# Network probe lives here (not doctor): opt-in ALLOW_NETWORK=1 only; unset
# or !=1 keeps the offline path byte-identical. Probe endpoint overrides
# (test seam): CHECK_MODEL_ROUTING_PROBE_OPENCODE_GO, CHECK_MODEL_ROUTING_PROBE_NVIDIA,
# CHECK_MODEL_ROUTING_PROBE_OPENCODE.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
cd "$(dirname "$0")/.."

bad=0
err() {
  echo "$*" >&2
  bad=1
}

command -v rg >/dev/null 2>&1 || {
  echo "check-model-routing: missing rg (ripgrep); refusing to fail open" >&2
  exit 64
}

# routing.json is the single routing home: missing/malformed fails closed
# here (runtime getters return empty; the checker gate must not pass).
# See conf-lib.sh routing section.
if ! dr_routing_config_ok; then
  err "routing.json: missing or malformed at $(dr_routing_config_path) (single routing home required)"
fi

# dsh patches: reasoningEffort must be one dsh can persist/replay.
# rg exit codes: 0=match, 1=no match, >=2=error (fail closed, never fail open).
_rg_rc=0
_rg_out="$(rg -n 'reasoningEffort:\s*(null|~)\s*$' dsh/models 2>/dev/null)" || _rg_rc=$?
if [ "$_rg_rc" -ge 2 ]; then
  err "rg failed (exit $_rg_rc) scanning dsh/models for null reasoningEffort; refusing to fail open"
elif [ -n "$_rg_out" ]; then
  err "dsh model patch uses null reasoningEffort; omit the field instead"
fi
_rg_rc=0
_rg_out="$(rg -n 'reasoningEffort:\s*\S+' dsh/models 2>/dev/null)" || _rg_rc=$?
if [ "$_rg_rc" -ge 2 ]; then
  err "rg failed (exit $_rg_rc) scanning dsh/models for reasoningEffort; refusing to fail open"
elif [ "$_rg_rc" -eq 0 ] && [ -n "$_rg_out" ]; then
  _rg_frc=0
  _rg_fout="$(printf '%s\n' "$_rg_out" | rg -v 'reasoningEffort:\s*(low|medium|high|xhigh|max)$' 2>/dev/null)" || _rg_frc=$?
  if [ "$_rg_frc" -ge 2 ]; then
    err "rg failed (exit $_rg_frc) filtering reasoningEffort values; refusing to fail open"
  elif [ -n "$_rg_fout" ]; then
    err "dsh model patch uses an unsupported reasoningEffort"
  fi
fi

CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(custom_providers "$PWD")}"
# Provider allowlist + free-smoke exception come from routing.json
# (conf-lib.sh cached getters; empty when config is missing).
provider_allowed() {
  local p="$1" _allowed
  for _allowed in $(dr_routing_allowed_providers); do
    [ "$p" = "$_allowed" ] && return 0
  done
  if [ -n "$CUSTOM_PROVIDERS" ]; then
    case ",$CUSTOM_PROVIDERS," in
      *",$p,"*) return 0 ;;
    esac
  fi
  return 1
}
model_provider_allowed() {
  local m="$1" p="${1%%/*}" _allowed
  [ "$m" = "$(dr_routing_smoke_model)" ] && return 0
  for _allowed in $(dr_routing_allowed_providers); do
    [ "$p" = "$_allowed" ] && return 0
  done
  if [ -n "$CUSTOM_PROVIDERS" ]; then
    case ",$CUSTOM_PROVIDERS," in
      *",$p,"*|*",$m,"*) return 0 ;;
    esac
  fi
  return 1
}

# dsh patches: provider and model must be one of the allowed routes.
for f in dsh/models/*.yml; do
  [ -e "$f" ] || continue
  provider=$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$f" | head -n1)
  model=$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$f" | head -n1)
  [ -n "$provider" ] || err "$f: missing provider"
  [ -n "$model" ] || err "$f: missing model"
  if ! provider_allowed "$provider"; then
    err "$f: provider not allowed: $provider"
  fi
done

# routing.json orchestrator must MATCH the dsh orchestrator seat config
# (dsh/models/orchestrator.yml stays the seat file; routing.json mirrors it).
# An orchestrator slug change therefore edits BOTH routing.json AND
# dsh/models/orchestrator.yml to match, then regenerates the ROUTING
# table. Getters return empty on missing/malformed routing.json and this
# checker fails closed.
if [ -f dsh/models/orchestrator.yml ]; then
  _orch_prov="$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' dsh/models/orchestrator.yml | head -n1)"
  _orch_model="$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' dsh/models/orchestrator.yml | head -n1)"
  _cfg_prov="$(dr_routing_orchestrator_provider)"
  _cfg_model="$(dr_routing_orchestrator_model_id)"
  _cfg_variant="$(dr_routing_orchestrator_variant)"
  _orch_effort="$(sed -n 's/^[[:space:]]*reasoningEffort:[[:space:]]*//p' dsh/models/orchestrator.yml | head -n1)"
  [ "$_orch_prov" = "$_cfg_prov" ] || err "routing.json orchestrator provider ($_cfg_prov) does not match dsh/models/orchestrator.yml provider ($_orch_prov)"
  [ "$_orch_model" = "$_cfg_model" ] || err "routing.json orchestrator model ($_cfg_model) does not match dsh/models/orchestrator.yml model ($_orch_model)"
  [ "$_cfg_variant" = "$_orch_effort" ] || err "routing.json orchestrator variant ($_cfg_variant) does not match dsh/models/orchestrator.yml reasoningEffort ($_orch_effort)"
fi

# opencode lanes: agent, model, and variant rules. One jq per lane file
# (validate + all fields TSV); invalid JSON / non-object fails closed.
for f in opencode/models/*.json; do
  [ -e "$f" ] || continue
  if ! _lane_line="$(jq -r '[.agent // "", .model // "", .variant // ""] | @tsv' "$f" 2>/dev/null)"; then
    err "$f: invalid JSON"
    continue
  fi
  IFS=$'\t' read -r agent model variant <<< "$_lane_line"

  case "$agent" in
    build|plan) ;;
    *) err "$f: agent must be build or plan (got '$agent')" ;;
  esac
  [ -n "$model" ] || err "$f: missing model"
  [[ "$model" == */* ]] || err "$f: model must be provider/model"
  [[ "$model" != *"#"* ]] || err "$f: model must not contain #variant"
  if ! model_provider_allowed "$model"; then
    err "$f: model provider not allowed: $model"
  fi
  case "$variant" in
    *"#"*) err "$f: variant must not contain #" ;;
  esac
  case "$f" in
    *review*.json)
      [ "$agent" = "plan" ] || err "$f: review lane must use the plan agent"
      ;;
  esac
done

if [ -f opencode/models/build.json ] && [ -f opencode/models/review.json ]; then
  b=$(dr_model_family "$(jq -r '.model' opencode/models/build.json)")
  r=$(dr_model_family "$(jq -r '.model' opencode/models/review.json)")
  [ "$b" != "$r" ] || err "default reviewer is the same family as the builder ($b); pick another rung"
fi

# ROUTING.md routing table and the opencode lane JSON files must never
# silently diverge (review finding #4). Fail closed on any disagreement.
if ! python3 - "$(dr_routing_config_path)" <<'PY'
import json
import re
import sys
from glob import glob

ROUTING_PATH = sys.argv[1] if len(sys.argv) > 1 else "routing.json"

LANES = {
    "Hard planning": ("planning.json", "planning-fallback.json"),
    "Structured decisions": ("decisions.json", "decisions-fallback.json"),
    "Audits": ("audits.json", "audits-fallback.json"),
    "Build": ("build.json", "build-fallback.json"),
    "Designer": ("designer.json", "designer-fallback.json"),
    "Tester": ("tester.json", "tester-fallback.json"),
    "Architect": ("architect.json", "architect-fallback.json"),
    "Review": ("review.json", "review-fallback.json"),
    "SEO / business": ("seo.json", "seo-fallback.json"),
}
# Columns come from the header row (first cell "Role") so a shifted or
# reordered table still maps the right cells. Missing column = fail closed.
COLS = ("Role", "Seat / agent", "Default", "Fallback 1")


def lane(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError):
        return None


def cells(row):
    return [c.strip() for c in row.strip().strip("|").split("|")]


def seat(cell):
    m = re.match(r"^`([^`]+)`\s+(\S+)$", cell)
    return (m.group(1), m.group(2)) if m else None


lines = open("ROUTING.md", encoding="utf-8").read().splitlines()
head = next((n for n, l in enumerate(lines) if l.strip() == "## Routing table"), None)
rows = []
if head is not None:
    for line in lines[head + 1:]:
        if line.startswith("## "):
            break
        if not line.startswith("|"):
            continue
        c = cells(line)
        if any(c) and set("".join(c)) - set("-: "):
            rows.append(c)

bad = []
seen = set()
# Header row = first row whose first cell is "Role"; its cells name the columns.
hrow = next((n for n, c in enumerate(rows) if c and c[0] == "Role"), None)
col = {}
if hrow is None:
    bad.append("table/lane mismatch: ROUTING.md routing table header row (column Role) not found")
else:
    for name in COLS:
        if name in rows[hrow]:
            col[name] = rows[hrow].index(name)
        else:
            bad.append("table/lane mismatch: ROUTING.md routing table column missing: " + name)
rslugs = set()
if len(col) == len(COLS):
    for c in rows[hrow + 1:]:
        role = c[col["Role"]] if col["Role"] < len(c) else ""
        if role == "Role":
            continue
        for _name in ("Default", "Fallback 1"):
            _idx = col[_name]
            _want = seat(c[_idx]) if _idx < len(c) else None
            if _want is not None:
                rslugs.add(_want[0])
        # dsh-seat rows have no opencode lane files; nothing to compare.
        if col["Seat / agent"] < len(c) and c[col["Seat / agent"]] == "dsh":
            continue
        if role not in LANES:
            bad.append("table/lane mismatch: unknown role in ROUTING.md routing table: " + role)
            continue
        seen.add(role)
        for name, label, slot in (("Default", "default", 0), ("Fallback 1", "fallback-1", 1)):
            idx = col[name]
            fname = LANES[role][slot]
            path = "opencode/models/" + fname
            want = seat(c[idx]) if idx < len(c) else None
            got = lane(path)
            if want is None:
                bad.append("table/lane mismatch: %s %s: ROUTING.md cell not parsable" % (role, label))
                continue
            if not isinstance(got, dict):
                bad.append("table/lane mismatch: %s %s: lane file missing or invalid JSON: %s" % (role, label, path))
                continue
            have = (got.get("model"), got.get("variant"))
            if have != want:
                bad.append("table/lane mismatch: %s %s: ROUTING.md says %s %s, %s has %s %s" % (role, label, want[0], want[1], path, have[0], have[1]))

for role, files in LANES.items():
    if role not in seen:
        bad.append("table/lane mismatch: %s: no row in ROUTING.md routing table" % role)

# Verified-minimal profile invariant: section exists, covers exactly the
# routing-table lanes (non-dsh rows in `seen`), every row's minimal model is
# the dsh orchestrator model. Missing section/row or mismatch = fail.
THINKING_MODELS = []
try:
    _routing_cfg = json.load(open(ROUTING_PATH, encoding="utf-8"))
    PROFILE_MODEL = _routing_cfg.get("minimal_profile_model") or ""
    _thinking = _routing_cfg.get("thinking_variant_models")
    if isinstance(_thinking, list):
        THINKING_MODELS = [p for p in _thinking if isinstance(p, str) and p]
except (OSError, ValueError):
    PROFILE_MODEL = ""
if not PROFILE_MODEL:
    bad.append("routing.json: minimal_profile_model missing or malformed (single routing home required)")
phead = next((n for n, l in enumerate(lines) if l.strip() == "## Verified-minimal profile"), None)
if phead is None:
    bad.append("verified-minimal profile: ROUTING.md section '## Verified-minimal profile' not found")
else:
    prows = []
    for line in lines[phead + 1:]:
        if line.startswith("## "):
            break
        if line.startswith("|"):
            c = cells(line)
            if any(c) and set("".join(c)) - set("-: "):
                prows.append(c)
    phrow = next((n for n, c in enumerate(prows) if c and c[0] == "Lane"), None)
    pcol = {}
    if phrow is None:
        bad.append("verified-minimal profile: table header row (column Lane) not found")
    else:
        for name in ("Lane", "Minimal model"):
            if name in prows[phrow]:
                pcol[name] = prows[phrow].index(name)
            else:
                bad.append("verified-minimal profile: table column missing: " + name)
    if len(pcol) == 2:
        pseen = set()
        for c in prows[phrow + 1:]:
            lane_name = c[pcol["Lane"]] if pcol["Lane"] < len(c) else ""
            if lane_name == "Lane":
                continue
            if lane_name == "Model slug":
                break
            if lane_name in pseen:
                bad.append("verified-minimal profile: duplicate lane row: " + lane_name)
                continue
            pseen.add(lane_name)
            cell = c[pcol["Minimal model"]] if pcol["Minimal model"] < len(c) else ""
            m = re.match(r"^`([^`]+)`$", cell)
            if m is None:
                bad.append("verified-minimal profile: %s: Minimal model cell not backtick-quoted slug: %s" % (lane_name, cell))
            elif m.group(1) != PROFILE_MODEL:
                bad.append("verified-minimal profile: %s: Minimal model must be %s (got %s)" % (lane_name, PROFILE_MODEL, m.group(1)))
        for lane_name in sorted(seen - pseen):
            bad.append("verified-minimal profile: missing lane row: " + lane_name)
        for lane_name in sorted(pseen - seen):
            bad.append("verified-minimal profile: lane not in routing table: " + lane_name)

    # Per-slug verification table (same section): header row Model slug,
    # covers every distinct routing-table slug exactly once, status restricted.
    vrow = next((n for n, c in enumerate(prows) if c and c[0] == "Model slug"), None)
    if vrow is None:
        bad.append("profile-verification: ROUTING.md verification table header row (column Model slug) not found")
    else:
        vcol = {}
        for name in ("Model slug", "Status"):
            if name in prows[vrow]:
                vcol[name] = prows[vrow].index(name)
            else:
                bad.append("profile-verification: table column missing: " + name)
        if len(vcol) == 2:
            vseen = set()
            vverified = set()
            for c in prows[vrow + 1:]:
                slug_cell = c[vcol["Model slug"]] if vcol["Model slug"] < len(c) else ""
                if slug_cell == "Model slug":
                    continue
                m = re.match(r"^`([^`]+)`$", slug_cell)
                slug = m.group(1) if m else slug_cell
                if slug in vseen:
                    bad.append("profile-verification: duplicate slug row: " + slug)
                    continue
                vseen.add(slug)
                status = c[vcol["Status"]] if vcol["Status"] < len(c) else ""
                if status not in ("verified", "unverified"):
                    bad.append("profile-verification: %s: status must be verified|unverified (got %s)" % (slug, status))
                elif status == "verified":
                    vverified.add(slug)
                    if slug != PROFILE_MODEL:
                        bad.append("profile-verification: %s: status verified allowed only for minimal-profile slug %s" % (slug, PROFILE_MODEL))
            for slug in sorted(rslugs - vseen):
                bad.append("profile-verification: missing slug row: " + slug)
            for slug in sorted(vseen - rslugs):
                bad.append("profile-verification: slug not in routing table: " + slug)
            if PROFILE_MODEL in rslugs and PROFILE_MODEL not in vverified:
                bad.append("profile-verification: %s: status must be verified (minimal-profile slug)" % PROFILE_MODEL)

for path in sorted(glob("opencode/models/*.json")):
    got = lane(path)
    if not isinstance(got, dict):
        continue
    model = got.get("model") or ""
    for _pat in THINKING_MODELS:
        if _pat in model and got.get("variant") != "thinking":
            bad.append("table/lane mismatch: %s uses %s with variant %s; must be thinking" % (path, _pat, got.get("variant")))

for line in bad:
    print(line, file=sys.stderr)
sys.exit(1 if bad else 0)
PY
then
  err "ROUTING.md table and opencode lane files disagree (see above)"
fi

# Generated-table drift: the committed section between the GENERATED
# ROUTING TABLE markers must equal generator output exactly. Fail naming
# the first differing row (generator: scripts/generate-routing-table.sh).
_gen_rc=0
_gen_tmp="$(mktemp)"
_gen_err_tmp="$(mktemp)"
ROUTING_JSON="$(dr_routing_config_path)" bash scripts/generate-routing-table.sh >"$_gen_tmp" 2>"$_gen_err_tmp" || _gen_rc=$?
if [ "$_gen_rc" -ne 0 ]; then
  err "routing table drift: generator failed (exit $_gen_rc): $(tr '\n' ' ' <"$_gen_err_tmp")"
elif [ "$(grep -c 'BEGIN GENERATED ROUTING TABLE' ROUTING.md || true)" != "1" ] || [ "$(grep -c 'END GENERATED ROUTING TABLE' ROUTING.md || true)" != "1" ]; then
  err "routing table drift: GENERATED ROUTING TABLE markers missing or duplicated in ROUTING.md"
else
  _committed_tmp="$(mktemp)"
  awk '/<!-- BEGIN GENERATED ROUTING TABLE -->/{f=1;next} /<!-- END GENERATED ROUTING TABLE -->/{f=0} f' ROUTING.md >"$_committed_tmp"
  if ! cmp -s "$_committed_tmp" "$_gen_tmp"; then
    _first_diff="$(diff "$_committed_tmp" "$_gen_tmp" 2>/dev/null | grep -E '^[<>]' | head -n1 || true)"
    err "routing table drift: committed section differs from generated table (first difference: ${_first_diff:-see diff}); run bash scripts/generate-routing-table.sh --write"
  fi
  rm -f "$_committed_tmp"
fi
rm -f "$_gen_tmp" "$_gen_err_tmp"

# sabo.toml [lanes] mirror: runner lanes come from per-workspace sabo.toml;
# present non-empty build/review/build_fallback models must match their
# opencode/models lane files. Missing toml/lanes = WARN only (per-workspace).
if [ -f sabo.toml ]; then
  if ! python3 - <<'PY'
import json
import sys

try:
    import tomllib
except ImportError:
    print("sabo.toml: tomllib unavailable; [lanes] mirror skipped", file=sys.stderr)
    sys.exit(0)
try:
    with open("sabo.toml", "rb") as fh:
        cfg = tomllib.load(fh)
except Exception as exc:
    print("sabo.toml: malformed TOML (%s); [lanes] mirror unverifiable" % exc, file=sys.stderr)
    sys.exit(1)
lanes = cfg.get("lanes") if isinstance(cfg.get("lanes"), dict) else {}
bad = False
for key, fname in (("build", "build.json"), ("review", "review.json"),
                   ("build_fallback", "build-fallback.json")):
    want = lanes.get(key)
    if not isinstance(want, str) or not want:
        print("WARN: sabo.toml [lanes] %s missing/empty (per-workspace runner config); skipping %s mirror check" % (key, key), file=sys.stderr)
        continue
    try:
        with open("opencode/models/" + fname, encoding="utf-8") as fh:
            lane_model = json.load(fh).get("model", "")
    except (OSError, ValueError, AttributeError):
        continue  # lane file already failed closed above
    if lane_model and want != lane_model:
        print("sabo.toml [lanes] %s model (%s) does not match opencode/models/%s model (%s)" % (key, want, fname, lane_model), file=sys.stderr)
        bad = True
sys.exit(1 if bad else 0)
PY
  then
    err "sabo.toml [lanes] models do not match opencode/models lane files (see above)"
  fi
else
  echo "WARN: sabo.toml missing (per-workspace runner config); skipping sabo.toml [lanes] mirror check" >&2
fi

[ "$bad" -eq 0 ] || exit 1

# Opt-in network probe: only when ALLOW_NETWORK is exactly '1'. Unset/!=1
# prints nothing and keeps behavior byte-identical to the offline path.
# Any HTTP status = reachable; transport error = fail. Endpoints are
# unauthenticated; overrides are the test seam.
if [ "${ALLOW_NETWORK:-}" = "1" ]; then
  PROBE_OPENCODE_GO="${CHECK_MODEL_ROUTING_PROBE_OPENCODE_GO:-https://opencode.ai/zen/go/v1/models}"
  PROBE_NVIDIA="${CHECK_MODEL_ROUTING_PROBE_NVIDIA:-https://integrate.api.nvidia.com/v1/models}"
  PROBE_OPENCODE="${CHECK_MODEL_ROUTING_PROBE_OPENCODE:-https://opencode.ai/zen/v1/models}"
  if ! command -v curl >/dev/null 2>&1; then
    err "probe: curl missing; refusing to fail open"
  else
    probe_err_file="$(mktemp)"
    probe_providers="$(
      for f in opencode/models/*.json; do
        [ -e "$f" ] || continue
        jq -r '.model // empty' "$f"
      done | cut -d/ -f1 | sort -u
    )"
    for probe_provider in $probe_providers; do
      case "$probe_provider" in
        opencode-go) probe_endpoint="$PROBE_OPENCODE_GO" ;;
        nvidia) probe_endpoint="$PROBE_NVIDIA" ;;
        opencode) probe_endpoint="$PROBE_OPENCODE" ;;
        *)
          err "probe: provider $probe_provider: no probe endpoint known"
          continue
          ;;
      esac
      probe_rc=0
      probe_code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$probe_endpoint" 2>"$probe_err_file")" || probe_rc=$?
      if [ "$probe_rc" -ne 0 ] || [ -z "$probe_code" ] || [ "$probe_code" = "000" ]; then
        probe_err_msg="$(tr '\n' ' ' <"$probe_err_file" | sed 's/[[:space:]]*$//')"
        err "probe: provider $probe_provider endpoint $probe_endpoint unreachable (curl exit $probe_rc, http_code ${probe_code:-000}): $probe_err_msg"
      else
        echo "probe: provider $probe_provider reachable (http $probe_code $probe_endpoint)"
      fi
    done
    rm -f "$probe_err_file"
  fi
  [ "$bad" -eq 0 ] || exit 1
fi

echo "model routing OK"
