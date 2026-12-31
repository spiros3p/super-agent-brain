#!/usr/bin/env bash
# A3 dependency patch auto-merge gate. Dry-run by default; --apply merges.
# Scans open PRs against dev and merges ONLY when ALL hold:
#   * base is dev (A3 is dev-only)
#   * branch is opencode/<ticket> and the ticket short is admitted
#     (present in .opencode-exec/dispatch-log.tsv col 7)
#   * every changed file is a dependency manifest/lockfile, and the PR diff
#     proves a patch-only bump: every removed/added semver pair in the patch
#     has same major.minor, patch up, no prerelease (unproven = skip)
#   * reviewDecision is APPROVED (missing review refused)
#   * status checks exist AND are all green (empty rollup is missing-ci,
#     never green; red/pending CI refused)
#   * additions+deletions <= 50 (default, --max-lines overrides)
#   * no never-list item in files/title/body/added diff lines (fail-closed)
#   * headRefOid present; --apply merges through pr-merge.sh, which re-runs
#     the footer/role-scope/reviewer-evidence gates and pins the head SHA
# PR bodies are multi-line (Agents & models footer); all title/body parsing
# stays inside JSON/python3. No tab/cut row splitting anywhere.
# Usage:
#   auto-merge-deps.sh [--repo <owner/repo>] [--base dev] [--limit N]
#     [--max-lines 50] [--apply] [--dispatch-log PATH]
# Env seams (tests/stubs):
#   GH_BIN        gh binary (default: scripts/gh-agent.sh if executable,
#                 else gh on PATH)
#   PR_MERGE_BIN  merge gate binary (default: scripts/pr-merge.sh)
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
# Gated env hook (P2-1): pull in conf-lib's test_hook_allowed when
# absent (side-effect free); GH_BIN env honored only under the flag.
if ! declare -F test_hook_allowed >/dev/null 2>&1 && [ -f "$ROOT/scripts/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/scripts/conf-lib.sh"
fi
GH_BIN="${GH_BIN:-}"
if ! { declare -F test_hook_allowed >/dev/null 2>&1 && test_hook_allowed; }; then
  GH_BIN=""
fi
if [ -z "$GH_BIN" ]; then
  if [ -x "$ROOT/scripts/gh-agent.sh" ]; then
    GH_BIN="$ROOT/scripts/gh-agent.sh"
  else
    GH_BIN="gh"
  fi
fi
# Shared merge-gate lib (scripts/pr-gate.sh, also used by pr-merge.sh — one
# detail fetch + one rollup definition for both paths). The lib resolves its
# gh binary from GH_AGENT_BIN; pin it to this script's GH_BIN seam.
GH_AGENT_BIN="$GH_BIN"
# shellcheck disable=SC1091
. "$ROOT/scripts/pr-gate.sh"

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
  # Shared-lib detail fetch (one gh call; extra fields are auto-merge's own).
  if ! prgate_fetch_detail "$REPO" "$PR_NUM" "$DETAIL_FILE" "additions,deletions,reviewDecision,files,url" 2>/dev/null; then
    echo "auto-merge-deps: SKIP #$PR_NUM gh-pr-view-failed"
    SKIPPED=$((SKIPPED+1))
    continue
  fi
  # Base check first, preserving the former python precedence (base, then CI).
  _pbase="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("baseRefName") or "?")' "$DETAIL_FILE" 2>/dev/null || printf '?')"
  if [ "$_pbase" != "$BASE" ]; then
    echo "auto-merge-deps: SKIP #$PR_NUM base-not-dev (${_pbase:-?})"
    SKIPPED=$((SKIPPED+1))
    continue
  fi
  # Shared-lib rollup gate: READY still requires a green rollup, exactly as
  # the former inline python parsed it (empty = missing-ci, else red-ci).
  if ! prgate_ci_green "$DETAIL_FILE"; then
    _roll_tok="$(python3 - "$DETAIL_FILE" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    roll = d.get("statusCheckRollup")
except Exception:
    print("missing")
    raise SystemExit(0)
if not isinstance(roll, list) or len(roll) == 0:
    print("missing")
else:
    tok = "UNKNOWN"
    for c in roll:
        if not isinstance(c, dict):
            tok = "UNKNOWN"
            break
        concl = c.get("conclusion")
        state = c.get("state")
        status = c.get("status")
        if concl is not None and str(concl).upper() in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            continue
        if concl is not None:
            tok = str(concl).upper()
        elif state is not None and str(state).upper() == "SUCCESS":
            continue
        elif state is not None:
            tok = str(state).upper()
        elif status is not None:
            tok = str(status).upper()
        break
    print(tok)
PY
)"
    if [ "$_roll_tok" = "missing" ]; then
      echo "auto-merge-deps: SKIP #$PR_NUM missing-ci (no-checks-reported)"
    else
      echo "auto-merge-deps: SKIP #$PR_NUM red-ci (check:${_roll_tok:-UNKNOWN})"
    fi
    SKIPPED=$((SKIPPED+1))
    continue
  fi
  PATCH_FILE="$TMPDIR/pr-$PR_NUM.patch"
  if ! "$GH_BIN" pr diff "$PR_NUM" "${REPO_ARGS[@]}" >"$PATCH_FILE" 2>/dev/null; then
    echo "auto-merge-deps: SKIP #$PR_NUM no-patch"
    SKIPPED=$((SKIPPED+1))
    continue
  fi

  # Full A3 verdict inside python3 on the raw detail JSON. Stdout is one
  # machine-safe line: READY <branch> <headOid> or SKIP <reason>. Title/body
  # (multi-line, tabs, Agents footer) never leave JSON.
  VERDICT="$(BASE="$BASE" MAX_LINES="$MAX_LINES" DISPATCH_LOG="$DISPATCH_LOG" DETAIL_FILE="$DETAIL_FILE" PATCH_FILE="$PATCH_FILE" python3 <<'PY'
import gzip, json, os, re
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

# Checks: gated before this verdict via prgate_ci_green (scripts/pr-gate.sh,
# shared with pr-merge.sh); green rollup already proven on DETAIL_FILE.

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
has_build = False
has_review = False
if short and re.fullmatch(r"[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)*", short):
    # Scan across rotated generations (.3.gz/.2.gz/.1.gz/current), the
    # same retained set ledger-lib.sh ledger_rows reads, so build/
    # review evidence that rotated out of the current file still admits.
    for suffix in (".3.gz", ".2.gz", ".1.gz", ""):
        path = log + suffix
        if not os.path.isfile(path):
            continue
        try:
            opener = gzip.open if suffix else open
            with opener(path, "rt", encoding="utf-8") as fh:
                for line in fh:
                    cols = line.rstrip("\n").split("\t")
                    if len(cols) >= 7 and cols[6] == short:
                        admitted = True
                        if cols[2] in ("build", "build-fallback"):
                            has_build = True
                        elif cols[2] in ("review", "review-fallback"):
                            has_review = True
        except (OSError, EOFError):
            continue
if not admitted:
    if any(os.path.isfile(log + s) for s in (".3.gz", ".2.gz", ".1.gz", "")):
        print(f"SKIP not-admitted (branch {branch or '?'})")
    else:
        print("SKIP no-dispatch-log (not-admitted)")
    raise SystemExit(0)
# pr-merge.sh (the --apply path) requires build+review dispatch evidence for
# the ticket; a GitHub APPROVED alone is not enough. Fail here, not at merge.
if not (has_build and has_review):
    print(f"SKIP missing-dispatch-evidence (build={has_build} review={has_review})")
    raise SystemExit(0)

# Never-list scan over files + title + body + added diff lines.
title = s(d.get("title", ""))
body = s(d.get("body", ""))
files = d.get("files") or []
paths = []
if isinstance(files, list):
    for f in files:
        if isinstance(f, dict):
            paths.append(str(f.get("path", "")))
        elif isinstance(f, str):
            paths.append(f)
try:
    patch_text = open(os.environ["PATCH_FILE"], encoding="utf-8", errors="replace").read()
except OSError:
    patch_text = ""
added_lines = [ln[1:] for ln in patch_text.splitlines()
               if ln.startswith("+") and not ln.startswith("+++")]
removed_lines = [ln[1:] for ln in patch_text.splitlines()
                 if ln.startswith("-") and not ln.startswith("---")]
scan = ("\n".join(paths) + "\n" + title + "\n" + body + "\n" + "\n".join(added_lines)).lower()
# Bare keywords match on word boundaries; legacy wildcards match as regex.
never_bare = ("migration", "terraform", "cloudflare", "wrangler", "stripe",
              "payment", "billing", "gdpr", "pii", "consent", "autonomy.md")
never_re = (r"schema.*sql", r"destructive.*sql", r"mass[- ]send",
            r"newsletter[- ]send", r"prod.*windmill", r"windmill.*secret",
            r"workspace.*admin", r"production.*merge",
            r"production.*deploy", r"review.*integrity")
hit = any(re.search(r"\b" + re.escape(k), scan) for k in never_bare) or any(
    re.search(p, scan) for p in never_re)
if hit:
    print("SKIP never-list-hit")
    raise SystemExit(0)

# Changed files must all be dependency manifests/lockfiles.
DEP_FILES = {"package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock",
             "bun.lockb", "Pipfile.lock", "poetry.lock", "go.mod", "go.sum",
             "Cargo.toml", "Cargo.lock", "Gemfile.lock", "composer.json",
             "composer.lock"}
def is_dep_file(p):
    base = p.rsplit("/", 1)[-1]
    return base in DEP_FILES or re.fullmatch(r"requirements(-dev)?\.txt", base) is not None
if not paths or not all(is_dep_file(p) for p in paths):
    print("SKIP non-dep-files")
    raise SystemExit(0)

# Patch-only proof from the diff itself: pair removed/added semvers in order.
SEMVER = re.compile(r"\b(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?\b")
removed_vers = SEMVER.findall("\n".join(removed_lines))
added_vers = SEMVER.findall("\n".join(added_lines))
if not removed_vers or len(removed_vers) != len(added_vers):
    print("SKIP not-a-patch-bump (unproven from patch)")
    raise SystemExit(0)
for (aMaj, aMin, aPat, aPre), (bMaj, bMin, bPat, bPre) in zip(removed_vers, added_vers):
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

# Line-pair proof: versions alone prove nothing about the rest of a line
# (an added postinstall script or a same-line dependency rename would pass
# the check above). Pair removed/added lines in order, strip semver tokens
# (and normalize the hash token on integrity lines), and require the
# remaining text of every pair to be byte-identical.
if len(removed_lines) != len(added_lines):
    print("SKIP not-a-patch-bump (unpaired-diff-lines)")
    raise SystemExit(0)
def stripped(line):
    s2 = SEMVER.sub("", line)
    if "integrity" in line.lower():
        s2 = re.sub(r'("integrity"\s*:\s*")[^"]*(")', r"\1HASH\2", s2)
        s2 = re.sub(r"sha\d+-[A-Za-z0-9+/=_-]+", "shaHASH", s2)
    return s2
for _r, _a in zip(removed_lines, added_lines):
    if stripped(_r) != stripped(_a):
        print("SKIP not-a-patch-bump (diff-line-mismatch)")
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
    PR_MERGE_BIN="${PR_MERGE_BIN:-$ROOT/scripts/pr-merge.sh}"
    MERGE_REPO="$REPO"
    if [ -z "$MERGE_REPO" ]; then
      MERGE_REPO="$("$GH_BIN" repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)"
    fi
    if [ -z "$MERGE_REPO" ]; then
      echo "auto-merge-deps: SKIP #$PR_NUM no-repo-for-pr-merge" >&2
      SKIPPED=$((SKIPPED+1))
    elif _merge_out="$("$PR_MERGE_BIN" "$MERGE_REPO" "$PR_NUM" --expect-head "$V_OID" 2>&1)"; then
      echo "auto-merge-deps: MERGED #$PR_NUM $V_BRANCH $V_OID"
      MERGED=$((MERGED+1))
    else
      echo "auto-merge-deps: SKIP #$PR_NUM merge-failed: $_merge_out" >&2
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
