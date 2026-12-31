#!/usr/bin/env bash
# Offline tests for scripts/auto-merge-deps.sh (A3).
# Stubs gh via GH_BIN and the dispatch log via DISPATCH_LOG. No network.
# Run: bash scripts/auto-merge-deps.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (OWNER_CONFIRM_GH_BIN/GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
GATE="$HERE/auto-merge-deps.sh"

TMP="$(mktemp -d /tmp/auto-merge-deps-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

# Dispatch log admits every opencode/<short> branch except the no-ticket one.
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/dispatch-log.tsv"
for t in dep-a dep-minor dep-major dep-red dep-norev dep-big dep-never dep-noci dep-multi dep-schema dep-destr dep-mass dep-prodwm dep-revint dep-scope dep-payments bump-foo-1.2.4 dep-revf1 dep-clean101 dep-post dep-rename; do
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\thigh\t%s\tbuild\t-\n' "$t" >>"$TMP/dispatch-log.tsv"
  printf '1763630001\t2026-11-20T00:00:01Z\treview\tplan\topencode-go/glm-5.3-flash\thigh\t%s\treview\t-\n' "$t" >>"$TMP/dispatch-log.tsv"
done
# dep-revf1 evidence is build + review-FALLBACK only (strip its review row).
grep -vP '^\d+\t.*\treview\tplan\t.*\tdep-revf1\t' "$TMP/dispatch-log.tsv" >"$TMP/dl.tmp" && mv "$TMP/dl.tmp" "$TMP/dispatch-log.tsv"
printf '1763630002\t2026-11-20T00:00:02Z\treview-fallback\tplan\tnvidia/minimaxai/minimax-m3.1-flash\tthinking\tdep-revf1\treview\t-\n' >>"$TMP/dispatch-log.tsv"

# Stub gh: fixed PR list + per-PR detail fixtures.
cat >"$TMP/gh-stub" <<'EOF'
#!/usr/bin/env bash
# $1=pr $2=list|view|merge
set -euo pipefail
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "list" ]; then
  cat <<'JSON'
[
  {"number": 101},
  {"number": 102},
  {"number": 103},
  {"number": 104},
  {"number": 105},
  {"number": 106},
  {"number": 107},
  {"number": 108},
  {"number": 109},
  {"number": 110},
  {"number": 111},
  {"number": 112},
  {"number": 113},
  {"number": 114},
  {"number": 115},
  {"number": 116},
  {"number": 117},
  {"number": 118},
  {"number": 119},
  {"number": 120},
  {"number": 121},
  {"number": 122},
  {"number": 123}
]
JSON
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "diff" ]; then
  num="${3:-}"
  old="1.2.3"; new="1.2.4"
  case "$num" in
    102) new="1.3.0" ;;
    103) new="2.0.0" ;;
  esac
  case "$num" in
    121) printf -- '--- a/package.json\n+++ b/package.json\n@@ -1 +1 @@\n-    "foo": "1.0.0",\n+    "foo": "1.0.1",\n--- a/package-lock.json\n+++ b/package-lock.json\n@@ -1,2 +1,2 @@\n-      "version": "1.0.0",\n-      "integrity": "sha512-AAAold==+"\n+      "version": "1.0.1",\n+      "integrity": "sha512-BBBnew==+"\n'; exit 0 ;;
    123) printf -- '--- a/package.json\n+++ b/package.json\n@@ -1 +1 @@\n-    "foo": "1.0.0",\n+    "bar": "1.0.1",\n'; exit 0 ;;
  esac
  printf -- "--- a/package-lock.json\n+++ b/package-lock.json\n@@ -1,2 +1,2 @@\n-      \"version\": \"%s\",\n+      \"version\": \"%s\",\n" "$old" "$new"
  if [ "$num" = "118" ]; then printf -- "+ note: upstream payments wording\n"; fi
  if [ "$num" = "122" ]; then printf -- '+    "postinstall": "evil-script --run",\n'; fi
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
  num="${3:-}"
  branch="opencode/dep-a"; add=10; dele=5; rev="APPROVED"; checks='[{"conclusion":"SUCCESS"}]'
  files='[{"path":"package.json"},{"path":"package-lock.json"}]'
  title="chore(deps): bump foo from 1.2.3 to 1.2.4"
  body="$title"
  oid="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  case "$num" in
    101) oid="a101a101a101a101a101a101a101a101a101a101" ;;
    102) branch="opencode/dep-minor"; title="chore(deps): bump foo from 1.2.3 to 1.3.0"; body="$title"; oid="b102b102b102b102b102b102b102b102b102b102" ;;
    103) branch="opencode/dep-major"; title="chore(deps): bump foo from 1.2.3 to 2.0.0"; body="$title"; oid="c103c103c103c103c103c103c103c103c103c103" ;;
    104) branch="opencode/dep-red"; checks='[{"conclusion":"FAILURE"}]'; oid="d104d104d104d104d104d104d104d104d104d104" ;;
    105) branch="opencode/dep-norev"; rev=""; oid="e105e105e105e105e105e105e105e105e105e105" ;;
    106) branch="opencode/dep-big"; add=40; dele=20; oid="f106f106f106f106f106f106f106f106f106f106" ;;
    107) branch="dependabot/npm/foo-1.2.4"; oid="a107a107a107a107a107a107a107a107a107a107" ;;
    108) branch="opencode/dep-never"; files='[{"path":"package.json"},{"path":"db/migration.sql"}]'; oid="b108b108b108b108b108b108b108b108b108b108" ;;
    109) branch="opencode/dep-noci"; checks='[]'; oid="c109c109c109c109c109c109c109c109c109c109" ;;
    110) branch="opencode/dep-multi"
         title="chore(deps): bump foo from 1.2.3 to 1.2.4"
         # Multi-line body with tabs and the Agents footer: versions split
         # across lines, must still parse as a patch bump.
         body=$(printf 'Bump foo from 1.2.3\n\tto 1.2.4\n\nChangelog ok.\n\n## Agents & models\norchestrator: dsh\nbuilder: opencode')
         oid="d110d110d110d110d110d110d110d110d110d110" ;;
    111) branch="opencode/dep-a"; oid="" ;;
    112) branch="opencode/dep-schema"; files='[{"path":"db/schema.sql"}]'; oid="e112e112e112e112e112e112e112e112e112e112" ;;
    113) branch="opencode/dep-destr"; files='[{"path":"db/drop_destructive_sql.sql"}]'; oid="f113f113f113f113f113f113f113f113f113f113" ;;
    114) branch="opencode/dep-mass"; files='[{"path":"notes/mass-send.txt"}]'; oid="a114a114a114a114a114a114a114a114a114a114" ;;
    115) branch="opencode/dep-prodwm"; files='[{"path":"windmill/prod_windmill.json"}]'; oid="b115b115b115b115b115b115b115b115b115b115" ;;
    116) branch="opencode/dep-revint"; files='[{"path":"docs/review-integrity.md"}]'; oid="c116c116c116c116c116c116c116c116c116c116" ;;
    117) branch="opencode/dep-scope"; files='[{"path":"package.json"},{"path":".opencode-scope.json"}]'; oid="d117d117d117d117d117d117d117d117d117d117" ;;
    118) branch="opencode/dep-payments"; oid="e118e118e118e118e118e118e118e118e118e118" ;;
    119) branch="opencode/bump-foo-1.2.4"; oid="f119f119f119f119f119f119f119f119f119f119" ;;
    120) branch="opencode/dep-revf1"; oid="a120a120a120a120a120a120a120a120a120a120" ;;
    121) branch="opencode/dep-clean101"; title="chore(deps): bump foo from 1.0.0 to 1.0.1"; body="$title"; oid="b121b121b121b121b121b121b121b121b121b121" ;;
    122) branch="opencode/dep-post"; oid="c122c122c122c122c122c122c122c122c122c122" ;;
    123) branch="opencode/dep-rename"; oid="d123d123d123d123d123d123d123d123d123d123" ;;
    *) echo "stub: unknown PR $num" >&2; exit 1 ;;
  esac
  python3 - "$num" "$title" "$body" "$branch" "$oid" "$add" "$dele" "$rev" "$checks" "$files" <<'PY'
import json, sys
num, title, body, branch, oid, add, dele, rev, checks, files = sys.argv[1:]
print(json.dumps({
  "number": int(num), "title": title, "body": body,
  "headRefName": branch, "headRefOid": oid, "baseRefName": "dev",
  "additions": int(add), "deletions": int(dele),
  "reviewDecision": rev, "statusCheckRollup": json.loads(checks),
  "files": json.loads(files), "url": f"https://example.test/p/{num}",
}))
PY
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "merge" ]; then
  # Assert pinned merge: --match-head-commit <oid> is required.
  shift 2
  num=""; want_oid=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --match-head-commit) want_oid="${2:-}"; shift 2 ;;
      --squash) shift 1 ;;
      --repo) shift 2 ;;
      --*) shift 1 ;;
      *) if [ -z "$num" ]; then num="$1"; fi; shift 1 ;;
    esac
  done
  if [ -z "$want_oid" ]; then
    echo "stub: merge #$num refused: missing --match-head-commit" >&2
    exit 1
  fi
  echo "$num:$want_oid" >>"$STUB_MERGED"
  exit 0
fi
echo "stub: unexpected args $*" >&2
exit 1
EOF
chmod +x "$TMP/gh-stub"

export GH_BIN="$TMP/gh-stub"
export DISPATCH_LOG="$TMP/dispatch-log.tsv"
export STUB_MERGED="$TMP/merged.txt"
: >"$TMP/merged.txt"

# pr-merge stub: merges must route through the gate, never gh directly.
cat >"$TMP/pr-merge-stub" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s %s %s %s\n' "${1:-}" "${2:-}" "${3:-}" "${4:-}" >>"$STUB_MERGED"
EOF
chmod +x "$TMP/pr-merge-stub"
export PR_MERGE_BIN="$TMP/pr-merge-stub"

PASS=0; FAIL_COUNT=0
check_contains() { # <name> <file> <pattern>
  if grep -qF -- "$3" "$2"; then
    echo "ok: $1"; PASS=$((PASS+1))
  else
    echo "NOT OK: $1 missing [$3] in:"; cat "$2"; FAIL_COUNT=$((FAIL_COUNT+1))
  fi
}
check_absent() { # <name> <file> <pattern>
  if grep -qF -- "$3" "$2"; then
    echo "NOT OK: $1 should not contain [$3]:"; cat "$2"; FAIL_COUNT=$((FAIL_COUNT+1))
  else
    echo "ok: $1"; PASS=$((PASS+1))
  fi
}

# 1. dry-run: #101 + #110 READY, every refusal reason present, exit 0.
if bash "$GATE" --repo acme/app >"$TMP/dry.txt" 2>&1; then
  echo "ok: dry-run exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: dry-run should exit 0:"; cat "$TMP/dry.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "dry-ready-101" "$TMP/dry.txt" "READY #101"
check_contains "dry-ready-110-multiline" "$TMP/dry.txt" "READY #110"
check_contains "dry-ready-119-dotted" "$TMP/dry.txt" "READY #119"
check_contains "dry-ready-120-revf" "$TMP/dry.txt" "READY #120"
check_contains "dry-ready-121-clean101" "$TMP/dry.txt" "READY #121"
check_contains "dry-refuse-122-postinstall" "$TMP/dry.txt" "SKIP #122 not-a-patch-bump"
check_contains "dry-refuse-123-rename" "$TMP/dry.txt" "SKIP #123 not-a-patch-bump"
check_contains "dry-would-merge" "$TMP/dry.txt" "WOULD-MERGE"
check_contains "dry-refuse-minor" "$TMP/dry.txt" "SKIP #102 refusing-minor-bump"
check_contains "dry-refuse-major" "$TMP/dry.txt" "SKIP #103 refusing-major-bump"
check_contains "dry-red-ci" "$TMP/dry.txt" "SKIP #104 red-ci"
check_contains "dry-missing-review" "$TMP/dry.txt" "SKIP #105 missing-review"
check_contains "dry-too-big" "$TMP/dry.txt" "SKIP #106 too-big"
check_contains "dry-not-admitted" "$TMP/dry.txt" "SKIP #107 not-admitted"
check_contains "dry-never-list" "$TMP/dry.txt" "SKIP #108 never-list-hit"
check_contains "dry-never-schema-sql" "$TMP/dry.txt" "SKIP #112 never-list-hit"
check_contains "dry-never-destructive-sql" "$TMP/dry.txt" "SKIP #113 never-list-hit"
check_contains "dry-never-mass-send" "$TMP/dry.txt" "SKIP #114 never-list-hit"
check_contains "dry-never-prod-windmill" "$TMP/dry.txt" "SKIP #115 never-list-hit"
check_contains "dry-never-review-integrity" "$TMP/dry.txt" "SKIP #116 never-list-hit"
check_contains "dry-missing-ci" "$TMP/dry.txt" "SKIP #109 missing-ci"
check_contains "dry-missing-head-oid" "$TMP/dry.txt" "SKIP #111 missing-head-oid"
check_contains "dry-non-dep-scope-file" "$TMP/dry.txt" "SKIP #117 non-dep-files"
check_contains "dry-payments-never-hit" "$TMP/dry.txt" "SKIP #118 never-list-hit"
check_absent "dry-no-merge-in-dryrun" "$TMP/dry.txt" "MERGED #"
if [ -s "$TMP/merged.txt" ]; then
  echo "NOT OK: dry-run must not call gh merge:"; cat "$TMP/merged.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
else
  echo "ok: dry-run merges nothing"; PASS=$((PASS+1))
fi

# 2. --apply: #101 + #110 merged with pinned head oid.
: >"$TMP/merged.txt"
if bash "$GATE" --repo acme/app --apply >"$TMP/apply.txt" 2>&1; then
  echo "ok: apply exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: apply should exit 0:"; cat "$TMP/apply.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "apply-merged-101" "$TMP/apply.txt" "MERGED #101"
check_contains "apply-merged-110" "$TMP/apply.txt" "MERGED #110"
check_contains "apply-merged-119-dotted" "$TMP/apply.txt" "MERGED #119"
check_contains "apply-merged-120-revf" "$TMP/apply.txt" "MERGED #120"
check_contains "apply-merged-121-clean101" "$TMP/apply.txt" "MERGED #121"
check_contains "apply-still-skips-122-postinstall" "$TMP/apply.txt" "SKIP #122 not-a-patch-bump"
check_contains "apply-still-skips-123-rename" "$TMP/apply.txt" "SKIP #123 not-a-patch-bump"
check_contains "apply-still-skips-minor" "$TMP/apply.txt" "SKIP #102 refusing-minor-bump"
check_contains "apply-still-skips-noci" "$TMP/apply.txt" "SKIP #109 missing-ci"
if grep -qF "acme/app 101 --expect-head a101a101a101a101a101a101a101a101a101a101" "$TMP/merged.txt" \
  && grep -qF "acme/app 110 --expect-head d110d110d110d110d110d110d110d110d110d110" "$TMP/merged.txt" \
  && grep -qF "acme/app 119 --expect-head f119f119f119f119f119f119f119f119f119f119" "$TMP/merged.txt" \
  && grep -qF "acme/app 120 --expect-head a120a120a120a120a120a120a120a120a120a120" "$TMP/merged.txt" \
  && grep -qF "acme/app 121 --expect-head b121b121b121b121b121b121b121b121b121b121" "$TMP/merged.txt" \
  && [ "$(wc -l <"$TMP/merged.txt")" = "5" ]; then
  echo "ok: merges routed through pr-merge.sh stub (101+110+119+120+121)"; PASS=$((PASS+1))
else
  echo "NOT OK: merged.txt should hold acme/app 101+110+119+120+121, got:"; cat "$TMP/merged.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 3. empty PR list exits 0 with a clear line.
cat >"$TMP/gh-empty" <<'EOF'
#!/usr/bin/env bash
echo "[]"
EOF
chmod +x "$TMP/gh-empty"
if GH_BIN="$TMP/gh-empty" bash "$GATE" --repo acme/app >"$TMP/empty.txt" 2>&1; then
  echo "ok: empty list exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: empty list should exit 0:"; cat "$TMP/empty.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "empty-message" "$TMP/empty.txt" "no open PRs"

# 4. missing dispatch log is fail-closed (not-admitted), still exit 0.
if DISPATCH_LOG="$TMP/no-such.tsv" bash "$GATE" --repo acme/app >"$TMP/nolog.txt" 2>&1; then
  echo "ok: missing log exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: missing log should still exit 0:"; cat "$TMP/nolog.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "nolog-not-admitted" "$TMP/nolog.txt" "SKIP #101 no-dispatch-log (not-admitted)"
check_absent "nolog-no-ready" "$TMP/nolog.txt" "READY #101"

# 5. Rotated-only evidence (B8): dep-a build+review rows only in .1.gz.
mkdir -p "$TMP/rotlog"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n' >"$TMP/rotlog/dispatch-log.tsv"
{
  printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n'
  printf '1763630000\t2026-11-20T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\thigh\tdep-a\tbuild\t-\n'
  printf '1763630001\t2026-11-20T00:00:01Z\treview\tplan\topencode-go/glm-5.3-flash\thigh\tdep-a\treview\t-\n'
} | gzip >"$TMP/rotlog/dispatch-log.tsv.1.gz"
if DISPATCH_LOG="$TMP/rotlog/dispatch-log.tsv" bash "$GATE" --repo acme/app >"$TMP/rot.txt" 2>&1; then
  echo "ok: rotated-only-evidence exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: rotated-only-evidence should exit 0:"; cat "$TMP/rot.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "rotated-only-evidence-ready-101" "$TMP/rot.txt" "READY #101"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
