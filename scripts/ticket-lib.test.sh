#!/usr/bin/env bash
# Offline tests for scripts/ticket_lib.py notify-token handling.
# Temp HOME holds agent.env + windmill.env; send() is tested against a mocked
# urlopen. No network, no repo writes.
# Run: bash scripts/ticket-lib.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SLUG="test-workspace"

TMP="$(mktemp -d /tmp/ticket-lib-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# Fixture HOME: agent.env carries WM_BASE_URL, windmill.env carries tokens.
mkhome() { # <dir> <base_url> <notify_token-or-empty>
  local dir="$1" base="$2" notify="$3"
  mkdir -p "$dir/.config/$SLUG"
  printf 'WM_BASE_URL=%s\nWM_AGENT_TOKEN=dev-token-must-not-be-used\n' "$base" \
    >"$dir/.config/$SLUG/agent.env"
  {
    printf 'WM_DEV_AGENT_TOKEN=dev-token-must-not-be-used\n'
    printf 'WM_PROD_VIEWER_TOKEN=prod-token-must-not-be-used\n'
    if [ -n "$notify" ]; then printf 'WM_NOTIFY_TOKEN=%s\n' "$notify"; fi
  } >"$dir/.config/$SLUG/windmill.env"
}

# 1. load_env loads agent.env but leaves windmill.env tokens out of os.environ.
FH="$TMP/home1"; mkhome "$FH" "https://wm.example.com" "notify-token-abc"
if HOME="$FH" WORKSPACE_SLUG="$SLUG" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/load.out" 2>&1; then
import os
for k in ("WM_BASE_URL", "WM_AGENT_TOKEN", "WM_NOTIFY_TOKEN", "NOTIFY_TOKEN",
          "WM_DEV_AGENT_TOKEN", "WM_PROD_VIEWER_TOKEN"):
    os.environ.pop(k, None)
import sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
ticket_lib.load_env()
assert os.environ.get("WM_BASE_URL") == "https://wm.example.com"
assert os.environ.get("WM_NOTIFY_TOKEN") is None
assert os.environ.get("WM_DEV_AGENT_TOKEN") is None
assert os.environ.get("WM_PROD_VIEWER_TOKEN") is None
print("load_env keeps windmill.env tokens out of os.environ")
PY
  ok "load_env keeps windmill.env tokens out of os.environ"
else
  not_ok "load_env keeps windmill.env tokens out of os.environ"; cat "$TMP/load.out"
fi

# 1b. Notify token is picked up: preset env wins, else the file key is read.
if HOME="$FH" WORKSPACE_SLUG="$SLUG" NOTIFY_TOKEN="preset-wins" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/preset.out" 2>&1; then
import os, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
assert ticket_lib._read_notify_token() == "preset-wins"
print("preset env wins")
PY
  ok "preset NOTIFY_TOKEN env wins over file"
else
  not_ok "preset NOTIFY_TOKEN env wins over file"; cat "$TMP/preset.out"
fi

if HOME="$FH" WORKSPACE_SLUG="$SLUG" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/filetoken.out" 2>&1; then
import os, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
for k in ("WM_NOTIFY_TOKEN", "NOTIFY_TOKEN", "WM_DEV_AGENT_TOKEN", "WM_PROD_VIEWER_TOKEN"):
    os.environ.pop(k, None)
import ticket_lib
assert ticket_lib._read_notify_token() == "notify-token-abc"
assert os.environ.get("WM_DEV_AGENT_TOKEN") is None
assert os.environ.get("WM_PROD_VIEWER_TOKEN") is None
print("file token picked up, others untouched")
PY
  ok "WM_NOTIFY_TOKEN picked up from file only"
else
  not_ok "WM_NOTIFY_TOKEN picked up from file only"; cat "$TMP/filetoken.out"
fi

# 2. send() hits the notify URL with the Bearer notify token (mocked urlopen),
# without loading other windmill.env tokens into os.environ.
if HOME="$FH" WORKSPACE_SLUG="$SLUG" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/send.out" 2>&1; then
import io, json, os, sys, urllib.request
sys.path.insert(0, os.environ.get("LIBDIR", "."))
for k in ("WM_BASE_URL", "WM_AGENT_TOKEN", "WM_NOTIFY_TOKEN", "NOTIFY_TOKEN",
          "WM_DEV_AGENT_TOKEN", "WM_PROD_VIEWER_TOKEN", "NOTIFY_WEBHOOK_URL"):
    os.environ.pop(k, None)
import ticket_lib
captured = {}
class FakeRes:
    def __enter__(self): return self
    def __exit__(self, *a): return False
    def read(self): return json.dumps({"sent": True, "message_id": 7}).encode()
def fake_urlopen(req, timeout=30):
    captured["url"] = req.full_url
    captured["auth"] = req.get_header("Authorization")
    return FakeRes()
urllib.request.urlopen = fake_urlopen
data = ticket_lib.send({"category": "INFO"})
assert data.get("sent") is True
want = f"https://wm.example.com/api/w/{os.environ['WORKSPACE_SLUG']}-dev/jobs/run_wait_result/p/f/ops/notify/send"
assert captured["url"] == want
assert captured["auth"] == "Bearer notify-token-abc"
assert os.environ.get("WM_DEV_AGENT_TOKEN") is None
assert os.environ.get("WM_PROD_VIEWER_TOKEN") is None
print("send uses Bearer notify token on the notify URL")
PY
  ok "send uses Bearer notify token on notify URL"
else
  not_ok "send uses Bearer notify token on notify URL"; cat "$TMP/send.out"
fi

# 3. Missing notify token with WM_BASE_URL raises a clear error; no fallback to WM_AGENT_TOKEN.
FH2="$TMP/home2"; mkhome "$FH2" "https://wm.example.com" ""
if HOME="$FH2" WORKSPACE_SLUG="$SLUG" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/missing.out" 2>&1
import os, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
for k in ("WM_NOTIFY_TOKEN", "NOTIFY_TOKEN", "WM_DEV_AGENT_TOKEN", "WM_PROD_VIEWER_TOKEN", "NOTIFY_WEBHOOK_URL"):
    os.environ.pop(k, None)
import ticket_lib
try:
    ticket_lib.send({"category": "INFO"})
except RuntimeError as exc:
    msg = str(exc)
    assert "WM_NOTIFY_TOKEN" in msg, msg
    assert "windmill.env" in msg, msg
    assert "WM_AGENT_TOKEN" not in msg, msg
else:
    raise SystemExit("send() should have raised RuntimeError")
PY
then
  ok "missing notify token raises clear error, no fallback"
else
  not_ok "missing notify token raises clear error, no fallback"; cat "$TMP/missing.out"
fi

# 4. Local-only mode: no notify config -> local ledger result, no error.
FH3="$TMP/home3"; mkdir -p "$FH3/.config/$SLUG"
if HOME="$FH3" WORKSPACE_SLUG="$SLUG" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/local.out" 2>&1
import os, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
for k in ("WM_BASE_URL", "NOTIFY_WEBHOOK_URL", "NOTIFY_TOKEN", "WM_NOTIFY_TOKEN", "WM_AGENT_TOKEN"):
    os.environ.pop(k, None)
import ticket_lib
data = ticket_lib.send({"category": "INFO"})
assert data.get("sent") is True and data.get("mode") == "local", data
print("local mode when no notify config")
PY
then
  ok "local-only mode sends locally without error"
else
  not_ok "local-only mode sends locally without error"; cat "$TMP/local.out"
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
