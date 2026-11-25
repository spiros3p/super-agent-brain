#!/usr/bin/env bash
# A3 dependency patch auto-merge gate. Dry-run by default; --apply merges.
# Scans open PRs against dev and merges ONLY when ALL hold:
#   * base is dev (A3 is dev-only)
#   * branch is opencode/<ticket> and the ticket short is admitted
#     (present in .opencode-exec/dispatch-log.tsv col 7)
#   * title+body carries a semver patch bump: same major.minor, patch up,
#     no prerelease suffix; minor/major bumps are refused
#   * reviewDecision is APPROVED (missing review refused)
#   * status checks exist AND are all green (empty rollup is missing-ci,
#     never green; red/pending CI refused)
#   * additions+deletions <= 50 (default, --max-lines overrides)
#   * no never-list item in files/title/body (fail-closed skip)
#   * headRefOid present (merge pins --match-head-commit to reviewed head)
# PR bodies are multi-line (Agents & models footer); all title/body parsing
# stays inside JSON/python3. No tab/cut row splitting anywhere.
# Usage:
#   auto-merge-deps.sh [--repo <owner/repo>] [--base dev] [--limit N]
#     [--max-lines 50] [--apply] [--dispatch-log PATH]
# Env seams (tests/stubs):
#   GH_BIN        gh binary (default: scripts/gh-agent.sh if executable,
#                 else gh on PATH)
#   DISPATCH_LOG  overrides --dispatch-log
# Exit 0 when the scan completes (even if nothing merged); 1 on usage or
# internal error (gh failure, missing log dir, bad JSON). Per-PR skips
# never fail the run; they are reported as SKIP lines.
set -euo pipefail

fail() {
  echo "auto-merge-deps: FAIL: $*" >&2
  exit 1
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
GH_BIN="${GH_BIN:-}"
if [ -z "$GH_BIN" ]; then
  if [ -x "$ROOT/scripts/gh-agent.sh" ]; then
    GH_BIN="$ROOT/scripts/gh-agent.sh"
  else
    GH_BIN="gh"
  fi
fi

REPO=""
BASE="dev"
LIMIT="50"
MAX_LINES="50"
APPLY=0
DISPATCH_LOG_OVERRIDE=""

usage() {
  cat <<EOF >&2
usage: $(basename "$0") [--repo <owner/repo>] [--base dev] [--limit N] [--max-lines 50] [--apply] [--dispatch-log PATH]
  default is dry-run (lists READY/WOULD-MERGE, merges nothing); --apply merges eligible PRs via gh
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) REPO="${2:?--repo needs a value}"; shift 2 ;;
    --base) BASE="${2:?--base needs a value}"; shift 2 ;;
    --limit) LIMIT="${2:?--limit needs a value}"; shift 2 ;;
    --max-lines) MAX_LINES="${2:?--max-lines needs a value}"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --dispatch-log) DISPATCH_LOG_OVERRIDE="${2:?--dispatch-log needs a value}"; shift 2 ;;
    -h|--help) usage; exit 1 ;;
    -*) fail "unknown flag $1" ;;
    *) fail "unexpected arg $1" ;;
  esac
done

case "$LIMIT" in
  ''|*[!0-9]*) fail "--limit must be a positive integer (got: $LIMIT)" ;;
esac
[ "$LIMIT" -ge 1 ] || fail "--limit must be >= 1"
case "$MAX_LINES" in
  ''|*[!0-9]*) fail "--max-lines must be a positive integer (got: $MAX_LINES)" ;;
esac
[ "$MAX_LINES" -ge 1 ] || fail "--max-lines must be >= 1"
[ -n "$BASE" ] || fail "--base must not be empty"

DISPATCH_LOG="${DISPATCH_LOG_OVERRIDE:-${DISPATCH_LOG:-$ROOT/.opencode-exec/dispatch-log.tsv}}"

command -v python3 >/dev/null 2>&1 || fail "python3 is required for JSON parsing"

REPO_ARGS=()
if [ -n "$REPO" ]; then
  REPO_ARGS=(--repo "$REPO")
fi

LIST_JSON="$("$GH_BIN" pr list --state open --base "$BASE" \
  --limit "$LIMIT" --json number \
  "${REPO_ARGS[@]}" 2>/dev/null)" || fail "gh pr list failed"
[ -n "$LIST_JSON" ] || fail "gh pr list returned empty output"

# PR numbers only (ints, one per line). Titles/bodies never cross the shell.
PR_NUMS="$(python3 - "$LIST_JSON" <<'PY'
import json, sys
try:
    items = json.loads(sys.argv[1])
except Exception as exc:
    print(f"BADJSON {exc}", file=sys.stderr)
    sys.exit(1)
if not isinstance(items, list):
    print("gh pr list JSON is not a list", file=sys.stderr)
    sys.exit(1)
for pr in items:
    if isinstance(pr, dict) and isinstance(pr.get("number"), int):
        print(pr["number"])
PY
)" || fail "could not parse gh pr list JSON"

if [ -z "$PR_NUMS" ]; then
  echo "auto-merge-deps: no open PRs against $BASE"
  exit 0
fi

TMPDIR="$(mktemp -d /tmp/auto-merge-deps.XXXXXX)"
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT INT TERM

READY=0; SKIPPED=0; MERGED=0
while IFS= read -r PR_NUM; do
  [ -n "$PR_NUM" ] || continue
  case "$PR_NUM" in
    ''|*[!0-9]*) fail "bad PR number from list JSON: $PR_NUM" ;;
  esac

  DETAIL_FILE="$TMPDIR/pr-$PR_NUM.json"
  if ! "$GH_BIN" pr view "$PR_NUM" --json number,title,body,headRefName,headRefOid,baseRefName,additions,deletions,reviewDecision,statusCheckRollup,files,url "${REPO_ARGS[@]}" >"$DETAIL_FILE" 2>/dev/null; then
    echo "auto-merge-deps: SKIP #$PR_NUM gh-pr-view-failed"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  # Full A3 verdict inside python3 on the raw detail JSON. Stdout is one
  # machine-safe line: READY <branch> <headOid> or SKIP <reason>. Title/body
  # (multi-line, tabs, Agents footer) never leave JSON.
  VERDICT="$(BASE="$BASE" MAX_LINES="$MAX_LINES" DISPATCH_LOG="$DISPATCH_LOG" DETAIL_FILE="$DETAIL_FILE" python3 <<'PY'
import json, os, re
base = os.environ["BASE"]
max_lines = int(os.environ["MAX_LINES"])
log = os.environ["DISPATCH_LOG"]
try:
    with open(os.environ["DETAIL_FILE"], encoding="utf-8") as fh:
        d = json.load(fh)
except Exception:
    print("SKIP bad-detail-json")
    raise SystemExit(0)

def s(v):
    return "" if v is None else str(v)

branch = s(d.get("headRefName", ""))
pbase = s(d.get("baseRefName", ""))
if pbase != base:
    print(f"SKIP base-not-dev ({pbase or '?'})")
    raise SystemExit(0)

# Checks: empty rollup is missing-ci, never green.
roll = d.get("statusCheckRollup")
if not isinstance(roll, list) or len(roll) == 0:
    print("SKIP missing-ci (no-checks-reported)")
    raise SystemExit(0)
for c in roll:
    if not isinstance(c, dict):
        print("SKIP red-ci (malformed-check)")
        raise SystemExit(0)
    concl = str(c.get("conclusion", "") or "").upper()
    state = str(c.get("state", "") or "").upper()
    status = str(c.get("status", "") or "").upper()
    if concl:
        if concl not in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            print(f"SKIP red-ci (check:{concl})")
            raise SystemExit(0)
    elif state:
        if state not in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            print(f"SKIP red-ci (check:{state})")
            raise SystemExit(0)
    elif status:
        if status not in ("COMPLETED", "SUCCESS"):
            print(f"SKIP red-ci (check:{status})")
            raise SystemExit(0)
    else:
        print("SKIP red-ci (check:UNKNOWN)")
        raise SystemExit(0)

rev = s(d.get("reviewDecision", ""))
if rev != "APPROVED":
    if rev in ("", "NONE", "REVIEW_REQUIRED"):
        print("SKIP missing-review")
    else:
        print(f"SKIP review-not-approved ({rev})")
    raise SystemExit(0)

try:
    add = int(d.get("additions", 0) or 0)
    dele = int(d.get("deletions", 0) or 0)
except (TypeError, ValueError):
    print("SKIP bad-diff-stat")
    raise SystemExit(0)
if add < 0 or dele < 0:
    print("SKIP bad-diff-stat")
    raise SystemExit(0)
total = add + dele
if total > max_lines:
    print(f"SKIP too-big ({total}>{max_lines})")
    raise SystemExit(0)

# Admitted ticket: opencode/<kebab> with short in dispatch-log col 7.
short = ""
if branch.startswith("opencode/"):
    short = branch[len("opencode/"):]
admitted = False
if short and re.fullmatch(r"[a-z0-9][a-z0-9-]*", short):
    try:
        with open(log, encoding="utf-8") as fh:
            for line in fh:
                cols = line.rstrip("\n").split("\t")
                if len(cols) >= 7 and cols[6] == short:
                    admitted = True
                    break
    except FileNotFoundError:
        admitted = False
if not admitted:
    try:
        with open(log, encoding="utf-8"):
            pass
        print(f"SKIP not-admitted (branch {branch or '?'})")
    except FileNotFoundError:
        print("SKIP no-dispatch-log (not-admitted)")
    raise SystemExit(0)

# Patch-only semver on title + multi-line body.
title = s(d.get("title", ""))
body = s(d.get("body", ""))
vers = re.findall(r"\b(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?\b", title + "\n" + body)
if len(vers) < 2:
    print("SKIP not-a-patch-bump (no semver pair)")
    raise SystemExit(0)
(aMaj, aMin, aPat, aPre), (bMaj, bMin, bPat, bPre) = vers[0], vers[1]
if aPre or bPre:
    print("SKIP refusing-non-patch (invalid/prerelease/rollback)")
    raise SystemExit(0)
aMaj, aMin, aPat = int(aMaj), int(aMin), int(aPat)
bMaj, bMin, bPat = int(bMaj), int(bMin), int(bPat)
if (aMaj, aMin) != (bMaj, bMin):
    if aMaj != bMaj:
        print("SKIP refusing-major-bump")
    else:
        print("SKIP refusing-minor-bump")
    raise SystemExit(0)
if not bPat > aPat:
    print("SKIP refusing-non-patch (invalid/prerelease/rollback)")
    raise SystemExit(0)

# Never-list scan over files + title + body.
files = d.get("files") or []
paths = []
if isinstance(files, list):
    for f in files:
        if isinstance(f, dict):
            paths.append(str(f.get("path", "")))
        elif isinstance(f, str):
            paths.append(f)
scan = ("\n".join(paths) + "\n" + title + "\n" + body).lower()
# Bare keywords match as substrings; legacy wildcards match as regex.
never_bare = ("migration", "terraform", "cloudflare", "wrangler", "stripe",
              "payment", "billing", "gdpr", "pii", "consent", "autonomy.md")
never_re = (r"schema.*sql", r"destructive.*sql", r"mass[- ]send",
            r"newsletter[- ]send", r"prod.*windmill", r"windmill.*secret",
            r"workspace.*admin", r"production.*merge",
            r"production.*deploy", r"review.*integrity")
hit = any(k in scan for k in never_bare) or any(
    re.search(p, scan) for p in never_re)
if hit:
    print("SKIP never-list-hit")
    raise SystemExit(0)

oid = s(d.get("headRefOid", ""))
if not re.fullmatch(r"[0-9a-fA-F]{4,64}", oid):
    print("SKIP missing-head-oid")
    raise SystemExit(0)
print(f"READY {branch} {oid}")
PY
)" || fail "could not evaluate PR #$PR_NUM"

  case "$VERDICT" in
    READY*)
      V_BRANCH="${VERDICT#READY }"
      V_BRANCH="${V_BRANCH%% *}"
      V_OID="${VERDICT##* }"
      if [ -z "${V_BRANCH:-}" ] || [ -z "${V_OID:-}" ] || [ "$V_BRANCH" = "READY" ]; then
        echo "auto-merge-deps: SKIP #$PR_NUM bad-verdict" >&2
        SKIPPED=$((SKIPPED+1))
        continue
      fi
      case "$V_OID" in
        ''|*[!0-9a-fA-F]*) echo "auto-merge-deps: SKIP #$PR_NUM missing-head-oid"; SKIPPED=$((SKIPPED+1)); continue ;;
      esac
      ;;
    SKIP*)
      V_REASON="${VERDICT#SKIP }"
      echo "auto-merge-deps: SKIP #$PR_NUM ${V_REASON:-unknown}"
      SKIPPED=$((SKIPPED+1))
      continue
      ;;
    *)
      echo "auto-merge-deps: SKIP #$PR_NUM bad-verdict" >&2
      SKIPPED=$((SKIPPED+1))
      continue
      ;;
  esac

  READY=$((READY+1))
  if [ "$APPLY" = "1" ]; then
    if "$GH_BIN" pr merge "$PR_NUM" --squash --match-head-commit "$V_OID" "${REPO_ARGS[@]}" >/dev/null 2>&1; then
      echo "auto-merge-deps: MERGED #$PR_NUM $V_BRANCH $V_OID"
      MERGED=$((MERGED+1))
    else
      echo "auto-merge-deps: SKIP #$PR_NUM merge-failed" >&2
      SKIPPED=$((SKIPPED+1))
    fi
  else
    echo "auto-merge-deps: READY #$PR_NUM $V_BRANCH $V_OID (dry-run, WOULD-MERGE)"
  fi
done <<EOF
$PR_NUMS
EOF

if [ "$APPLY" = "1" ]; then
  echo "auto-merge-deps: done ready=$READY merged=$MERGED skipped=$SKIPPED"
else
  echo "auto-merge-deps: done ready=$READY skipped=$SKIPPED (dry-run; pass --apply to merge)"
fi
