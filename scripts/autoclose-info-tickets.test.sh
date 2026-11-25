#!/usr/bin/env bash
# Offline tests for scripts/autoclose-info-tickets.py (A4).
# Builds a temp TICKETS.md fixture; no network, no Windmill send.
# Run: bash scripts/autoclose-info-tickets.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="$HERE/autoclose-info-tickets.py"

TMP="$(mktemp -d /tmp/autoclose-info-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

FIX="$TMP/TICKETS.md"
NOW="2026-11-21 12:00"

write_fixture() {
  cat >"$FIX" <<'EOF'
# TICKETS.md - Telegram ticket index (gitignored, operational state)

| Ticket | Cat | Status | Opened | Branch | Summary | Action | Links | Msg ID | Reminded | Answered | Closed |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `t1-old` | INFO | stale | 2026-11-01 10:00 | `opencode/dep-a` | old info | none | - | 1 | 2026-11-02 10:00 | - | - |
| `t2-young` | INFO | stale | 2026-11-21 11:00 | `opencode/dep-b` | young info | none | - | 2 | - | - | - |
| `t3-open` | INFO | open | 2026-11-01 10:00 | `opencode/dep-c` | open info | none | - | 3 | - | - | - |
| `t4-action` | ACTION | stale | 2026-11-01 10:00 | `opencode/dep-d` | action item | do thing | - | 4 | - | - | - |
| `t5-answered` | INFO | answered | 2026-11-01 10:00 | `opencode/dep-e` | answered info | none | - | 5 | - | 2026-11-02 10:00 | - |
| `t6-blocked` | BLOCKED | stale | 2026-11-01 10:00 | `opencode/dep-f` | blocked item | wait | - | 6 | - | - | - |
| `t7-review` | REVIEW | stale | 2026-11-01 10:00 | `opencode/dep-g` | review item | review | - | 7 | - | - | - |
| `t8-baddate` | INFO | stale | not-a-date | `opencode/dep-h` | bad date | none | - | 8 | - | - | - |
EOF
}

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

# 1. dry-run: only t1-old CLOSE; everything else SKIP with the right reason.
write_fixture
cp "$FIX" "$TMP/before.md"
if python3 "$GATE" --tickets "$FIX" --now "$NOW" >"$TMP/dry.txt" 2>&1; then
  echo "ok: dry-run exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: dry-run should exit 0:"; cat "$TMP/dry.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "dry-close-old" "$TMP/dry.txt" "CLOSE \`t1-old\`"
check_contains "dry-young" "$TMP/dry.txt" "SKIP \`t2-young\` too-young"
check_contains "dry-open-not-stale" "$TMP/dry.txt" "SKIP \`t3-open\` not-stale"
check_contains "dry-never-action" "$TMP/dry.txt" "SKIP \`t4-action\` never-action"
check_contains "dry-never-answered" "$TMP/dry.txt" "SKIP \`t5-answered\` never-answered"
check_contains "dry-never-blocked" "$TMP/dry.txt" "SKIP \`t6-blocked\` never-blocked"
check_contains "dry-never-review" "$TMP/dry.txt" "SKIP \`t7-review\` never-review"
check_contains "dry-bad-date" "$TMP/dry.txt" "SKIP \`t8-baddate\` bad-opened-date"
if cmp -s "$FIX" "$TMP/before.md"; then
  echo "ok: dry-run changes nothing"; PASS=$((PASS+1))
else
  echo "NOT OK: dry-run must not modify the file"; FAIL_COUNT=$((FAIL_COUNT+1))
fi

# 2. --apply: closes only t1-old with the pinned stamp; rest untouched.
if python3 "$GATE" --tickets "$FIX" --now "$NOW" --apply >"$TMP/apply.txt" 2>&1; then
  echo "ok: apply exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: apply should exit 0:"; cat "$TMP/apply.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "apply-summary" "$TMP/apply.txt" "closed=1"
T1_LINE="$(grep -F '`t1-old`' "$FIX")"
check_contains "apply-t1-closed" "$FIX" "| closed |"
case "$T1_LINE" in
  *"$NOW"*) echo "ok: t1 stamp is pinned now"; PASS=$((PASS+1)) ;;
  *) echo "NOT OK: t1 Closed should carry [$NOW], got: $T1_LINE"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
esac
for t in t2-young t3-open t4-action t5-answered t6-blocked t7-review t8-baddate; do
  line="$(grep -F "\`$t\`" "$FIX")"
  case "$line" in
    *"| closed |"*) echo "NOT OK: $t must stay unclosed: $line"; FAIL_COUNT=$((FAIL_COUNT+1)) ;;
    *) echo "ok: $t untouched"; PASS=$((PASS+1)) ;;
  esac
done

# 3. second --apply is idempotent: t1 now already-closed, nothing new closed.
if python3 "$GATE" --tickets "$FIX" --now "$NOW" --apply >"$TMP/apply2.txt" 2>&1; then
  echo "ok: re-apply exits 0"; PASS=$((PASS+1))
else
  echo "NOT OK: re-apply should exit 0:"; cat "$TMP/apply2.txt"; FAIL_COUNT=$((FAIL_COUNT+1))
fi
check_contains "reapply-zero" "$TMP/apply2.txt" "closed=0"
check_contains "reapply-already-closed" "$TMP/apply2.txt" "SKIP \`t1-old\` already-closed"

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
