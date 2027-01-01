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
cp "$HERE/conf-lib.sh" "$TMP/scripts/conf-lib.sh"
# Fixture platform root: origin remote owner/repo marks $TMP as the
# platform repo itself (pr-notify canonical key rule -> 'platform').
git init -q "$TMP"
git -C "$TMP" remote add origin https://github.com/owner/repo.git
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
export ROLE_SCOPE_ALLOW_TESTS=1 # sonnet-audit-2 P2-1: env-hook seams (OWNER_CONFIRM_GH_BIN/GH_AGENT_BIN/GH_BIN/GH_AGENT) honored only under this flag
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

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
