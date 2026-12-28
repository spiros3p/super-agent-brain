#!/usr/bin/env bash
# Print the ROUTING.md routing table (header + rows) generated from
# opencode/models/<lane>.json lane files (agent/model/variant per lane,
# default + fallback) + the routing.json orchestrator row.
# Seat column: orchestrator row seat is plain "dsh"; opencode rows are
# "opencode `<agent>`" with the agent read from the lane file. Role->lane
# mapping lives in LANES below (role text must reproduce ROUTING.md wording).
# Orchestrator fallback rung comes from dsh/models/orchestrator-fallback.yml
# (provider/model/reasoningEffort); terminal column is always "queue".
# Usage: generate-routing-table.sh [--write]
#   (no args)  print table to stdout
#   --write    replace the section between <!-- BEGIN GENERATED ROUTING TABLE -->
#              and <!-- END GENERATED ROUTING TABLE --> markers in ROUTING.md
# Fails loud (exit 2) when routing.json/lane files are missing or malformed,
# or --write markers are absent/duplicated. routing.json is the single home
# for the orchestrator slug; this script hard-codes no slugs (lane files and
# routing.json carry them). Drift guard: scripts/check-model-routing.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

python3 - "$@" <<'PY'
import json
import os
import re
import sys

WRITE = "--write" in sys.argv[1:]
unknown = [a for a in sys.argv[1:] if a not in ("--write",)]
if unknown:
    print("generate-routing-table: unknown arg %s" % unknown[0], file=sys.stderr)
    sys.exit(2)

# Role -> (lane base, seat kind). Order = ROUTING.md row order.
LANES = [
    ("Orchestrator loop", None, "dsh"),
    ("Hard planning", "planning", "opencode"),
    ("Structured decisions", "decisions", "opencode"),
    ("Audits", "audits", "opencode"),
    ("Build", "build", "opencode"),
    ("Designer", "designer", "opencode"),
    ("Tester", "tester", "opencode"),
    ("Architect", "architect", "opencode"),
    ("Review", "review", "opencode"),
    ("SEO / business", "seo", "opencode"),
]


def fail(msg):
    print("generate-routing-table: " + msg, file=sys.stderr)
    sys.exit(2)


def load_json(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, ValueError) as exc:
        fail("cannot read/parse %s (%s)" % (path, exc))


def yml_field(path, key):
    try:
        text = open(path, encoding="utf-8").read()
    except OSError as exc:
        fail("cannot read %s (%s)" % (path, exc))
    m = re.search(r"^[ \t]*" + re.escape(key) + r":[ \t]*(\S+)", text, re.M)
    return m.group(1) if m else ""


# Single resolution rule: ROUTING_JSON env overrides the config path,
# else routing.json at the repo root (this script cd's there above) —
# same rule as dispatch-rules.sh dr_routing_config_path.
ROUTING_PATH = os.environ.get("ROUTING_JSON") or "routing.json"
cfg = load_json(ROUTING_PATH)
try:
    orch = cfg["orchestrator"]
    orch_slug = orch["provider"] + "/" + orch["model"]
    orch_variant = orch["variant"]
except (KeyError, TypeError, AttributeError):
    fail("%s: orchestrator{provider,model,variant} missing or malformed" % ROUTING_PATH)

fb_prov = yml_field("dsh/models/orchestrator-fallback.yml", "provider")
fb_model = yml_field("dsh/models/orchestrator-fallback.yml", "model")
fb_eff = yml_field("dsh/models/orchestrator-fallback.yml", "reasoningEffort")
if not (fb_prov and fb_model and fb_eff):
    fail("dsh/models/orchestrator-fallback.yml: provider/model/reasoningEffort missing")

rows = []
rows.append("| Role | Seat / agent | Default | Fallback 1 | Fallback 2 / terminal |")
rows.append("|---|---|---|---|---|")
rows.append("| Orchestrator loop | dsh | `%s` %s | `%s/%s` %s | queue |" % (orch_slug, orch_variant, fb_prov, fb_model, fb_eff))
for role, lane, seat_kind in LANES[1:]:
    default = load_json("opencode/models/%s.json" % lane)
    fallback = load_json("opencode/models/%s-fallback.json" % lane)
    try:
        seat = "opencode `%s`" % default["agent"]
        dcell = "`%s` %s" % (default["model"], default["variant"])
        fcell = "`%s` %s" % (fallback["model"], fallback["variant"])
    except (KeyError, TypeError):
        fail("opencode/models/%s*.json: agent/model/variant missing" % lane)
    rows.append("| %s | %s | %s | %s | queue |" % (role, seat, dcell, fcell))

table = "\n".join(rows) + "\n"
if not WRITE:
    sys.stdout.write(table)
    sys.exit(0)

text = open("ROUTING.md", encoding="utf-8").read()
begin = "<!-- BEGIN GENERATED ROUTING TABLE -->"
end = "<!-- END GENERATED ROUTING TABLE -->"
if text.count(begin) != 1 or text.count(end) != 1:
    fail("ROUTING.md: GENERATED ROUTING TABLE markers missing or duplicated")
head, rest = text.split(begin, 1)
_, tail = rest.split(end, 1)
open("ROUTING.md", "w", encoding="utf-8").write(head + begin + "\n" + table + end + tail)
PY
