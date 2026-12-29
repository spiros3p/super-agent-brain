#!/usr/bin/env bash
# Offline tests for scripts/pr-notify.sh: GH_AGENT stub + ticket.py stub.
# Pins that PR lookup routes through gh-agent.sh, never bare gh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/pr-notify-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

mkdir -p "$TMP/scripts" "$TMP/bin"
cp "$HERE/pr-notify.sh" "$TMP/scripts/pr-notify.sh"
cp "$HERE/queue-lib.sh" "$TMP/scripts/queue-lib.sh"
cat >"$TMP/scripts/ticket.py" <<'EOF'
import os, sys
with open(os.environ["PN_TICKET_LOG"], "a", encoding="utf-8") as f:
    f.write(repr(sys.argv[1:]) + "\n")
EOF
cat >"$TMP/bin/gh-agent-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"${PN_GH_LOG:?}"
printf '%s' "${PN_GH_JSON:?}"
EOF
cat >"$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "bare gh must not be called: $*" >&2
exit 99
EOF
chmod +x "$TMP/bin/gh-agent-stub" "$TMP/bin/gh" "$TMP/scripts/ticket.py"

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2' want '$3')"; fi; }

export PN_GH_LOG="$TMP/gh.log" PN_TICKET_LOG="$TMP/ticket.log"
export GH_AGENT="$TMP/bin/gh-agent-stub"
export PATH="$TMP/bin:$PATH"

# 1. OPEN PR -> gh-agent stub queried once, ticket.py notified with fields.
export PN_GH_JSON='{"url":"https://example.invalid/pr/42","title":"Fix stuff","headRefName":"opencode/t1","state":"OPEN"}'
: >"$PN_GH_LOG"; : >"$PN_TICKET_LOG"
rc=0
bash "$TMP/scripts/pr-notify.sh" owner/repo 42 "what changed" >"$TMP/open.out" 2>"$TMP/open.err" || rc=$?
eq "open-exit" "$rc" "0"
eq "open-gh-agent-calls" "$(wc -l <"$PN_GH_LOG" | tr -d ' ')" "1"
case "$(cat "$PN_GH_LOG")" in
  *"pr view 42 --repo owner/repo --json url,title,headRefName,state,headRefOid"*) ok "open-gh-agent-args" ;;
  *) bad "open-gh-agent-args: $(cat "$PN_GH_LOG")" ;;
esac
if grep -qF -- "['pr', '--repo', 'repo', '--number', '42', '--title', 'Fix stuff', '--url', 'https://example.invalid/pr/42', '--branch', 'opencode/t1', '--context', 'what changed']" "$PN_TICKET_LOG"; then
  ok "open-ticket-args"
else
  bad "open-ticket-args: $(cat "$PN_TICKET_LOG")"
fi

# 2. Non-OPEN PR -> no notification, exit 0.
export PN_GH_JSON='{"url":"https://example.invalid/pr/43","title":"Merged","headRefName":"opencode/t2","state":"MERGED"}'
: >"$PN_GH_LOG"; : >"$PN_TICKET_LOG"
rc=0
bash "$TMP/scripts/pr-notify.sh" owner/repo 43 "merged" >"$TMP/closed.out" 2>"$TMP/closed.err" || rc=$?
eq "closed-exit" "$rc" "0"
eq "closed-gh-agent-calls" "$(wc -l <"$PN_GH_LOG" | tr -d ' ')" "1"
eq "closed-no-ticket-call" "$(wc -c <"$PN_TICKET_LOG" | tr -d ' ')" "0"
if grep -qF -- "MERGED; no notification" "$TMP/closed.err"; then
  ok "closed-msg"
else
  bad "closed-msg: $(cat "$TMP/closed.err")"
fi

# 3. Default route (GH_AGENT unset) uses scripts/gh-agent.sh.
cp "$TMP/bin/gh-agent-stub" "$TMP/scripts/gh-agent.sh"
chmod +x "$TMP/scripts/gh-agent.sh"
export PN_GH_JSON='{"url":"https://example.invalid/pr/44","title":"Default route","headRefName":"opencode/t3","state":"OPEN"}'
: >"$PN_GH_LOG"; : >"$PN_TICKET_LOG"
rc=0
( unset GH_AGENT; bash "$TMP/scripts/pr-notify.sh" owner/repo 44 "default route" ) >"$TMP/default.out" 2>"$TMP/default.err" || rc=$?
eq "default-exit" "$rc" "0"
eq "default-gh-agent-calls" "$(wc -l <"$PN_GH_LOG" | tr -d ' ')" "1"
case "$(cat "$PN_GH_LOG")" in
  *"pr view 44 --repo owner/repo --json url,title,headRefName,state,headRefOid"*) ok "default-gh-agent-args" ;;
  *) bad "default-gh-agent-args: $(cat "$PN_GH_LOG")" ;;
esac
if grep -qF -- "'--number', '44'" "$PN_TICKET_LOG"; then ok "default-ticket-call"; else bad "default-ticket-call"; fi

# 4. S4 receipt consumption: matching head -> verdict+reviewer lines
# appended to context; mismatched head -> context unchanged.
mkdir -p "$TMP/state/runs/owner__repo__t1"
{
  printf '# Delivery receipt — t1\n'
  printf 'repo: owner/repo\n'
  printf 'head: abc123head\n'
  printf 'ticket: t1\n'
  printf 'verdict: ok\n'
  printf 'reviewer model: prov/mod (as-run prov/mod, state verified)\n'
} >"$TMP/state/runs/owner__repo__t1/receipt.md"
export PN_GH_JSON='{"url":"https://example.invalid/pr/45","title":"Receipt match","headRefName":"opencode/t1","state":"OPEN","headRefOid":"abc123head"}'
: >"$PN_GH_LOG"; : >"$PN_TICKET_LOG"
rc=0
ROLE_SCOPE_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$TMP/state" bash "$TMP/scripts/pr-notify.sh" owner/repo 45 "receipt ctx" >"$TMP/receipt.out" 2>"$TMP/receipt.err" || rc=$?
eq "receipt-match-exit" "$rc" "0"
if grep -qF -- "'--context', 'receipt ctx; verdict: ok; reviewer model: prov/mod (as-run prov/mod, state verified)'" "$PN_TICKET_LOG"; then
  ok "receipt-match-context-gains-verdict"
else
  bad "receipt-match-context-gains-verdict: $(cat "$PN_TICKET_LOG")"
fi
export PN_GH_JSON='{"url":"https://example.invalid/pr/46","title":"Receipt mismatch","headRefName":"opencode/t1","state":"OPEN","headRefOid":"different999"}'
: >"$PN_GH_LOG"; : >"$PN_TICKET_LOG"
rc=0
ROLE_SCOPE_ALLOW_TESTS=1 OPENCODE_EXEC_STATE="$TMP/state" bash "$TMP/scripts/pr-notify.sh" owner/repo 46 "receipt ctx" >"$TMP/receipt2.out" 2>"$TMP/receipt2.err" || rc=$?
eq "receipt-mismatch-exit" "$rc" "0"
if grep -qF -- "'--context', 'receipt ctx'" "$PN_TICKET_LOG" && ! grep -qF "verdict: ok" "$PN_TICKET_LOG"; then
  ok "receipt-mismatch-context-unchanged"
else
  bad "receipt-mismatch-context-unchanged: $(cat "$PN_TICKET_LOG")"
fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
