#!/usr/bin/env bash
# Validate model routing files for both seats. Fails on stale effort values,
# illegal lanes, or a same-family default reviewer.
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
provider_allowed() {
  local p="$1"
  case "$p" in
    opencode-go|nvidia) return 0 ;;
  esac
  if [ -n "$CUSTOM_PROVIDERS" ]; then
    case ",$CUSTOM_PROVIDERS," in
      *",$p,"*) return 0 ;;
    esac
  fi
  return 1
}
model_provider_allowed() {
  local m="$1" p="${1%%/*}"
  case "$m" in
    opencode-go/*|nvidia/*|opencode/deepseek-v4.1-flash-free) return 0 ;;
  esac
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

# opencode lanes: agent, model, and variant rules.
for f in opencode/models/*.json; do
  [ -e "$f" ] || continue
  if ! jq -e . "$f" >/dev/null 2>&1; then
    err "$f: invalid JSON"
    continue
  fi
  agent=$(jq -r '.agent // empty' "$f")
  model=$(jq -r '.model // empty' "$f")
  variant=$(jq -r '.variant // empty' "$f")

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

family() {
  case "$1" in
    *muse*) echo muse ;;
    *gemini*) echo google ;;
    *claude*) echo anthropic ;;
    *step-5*) echo stepfun ;;
    *minimax*) echo minimax ;;
    *deepseek*) echo deepseek ;;
    *glm*) echo glm ;;
    *kimi*) echo moonshot ;;
    *) echo "$1" ;;
  esac
}

if [ -f opencode/models/build.json ] && [ -f opencode/models/review.json ]; then
  b=$(family "$(jq -r '.model' opencode/models/build.json)")
  r=$(family "$(jq -r '.model' opencode/models/review.json)")
  [ "$b" != "$r" ] || err "default reviewer is the same family as the builder ($b); pick another rung"
fi

# ROUTING.md routing table and the opencode lane JSON files must never
# silently diverge (review finding #4). Fail closed on any disagreement.
if ! python3 - <<'PY'
import json
import re
import sys
from glob import glob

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
if len(col) == len(COLS):
    for c in rows[hrow + 1:]:
        role = c[col["Role"]] if col["Role"] < len(c) else ""
        if role == "Role":
            continue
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

for path in sorted(glob("opencode/models/*.json")):
    got = lane(path)
    if not isinstance(got, dict):
        continue
    model = got.get("model") or ""
    if "minimax-m3.1-flash" in model and got.get("variant") != "thinking":
        bad.append("table/lane mismatch: %s uses minimax-m3.1-flash with variant %s; must be thinking" % (path, got.get("variant")))

for line in bad:
    print(line, file=sys.stderr)
sys.exit(1 if bad else 0)
PY
then
  err "ROUTING.md table and opencode lane files disagree (see above)"
fi

[ "$bad" -eq 0 ] || exit 1
echo "model routing OK"
