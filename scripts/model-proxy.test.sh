#!/usr/bin/env bash
# Offline tests for scripts/model-proxy.py (sonnet-audit-2 P2-5): stub
# upstream on 127.0.0.1 + proxy subprocess. Verifies token auth, real-key
# injection, SSE passthrough, path allowlist, body cap. No network off-box.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROXY="$HERE/model-proxy.py"

TMP="$(mktemp -d /tmp/model-proxy-test.XXXXXX)"
cleanup() {
  [ -n "${PROXY_PID:-}" ] && kill "$PROXY_PID" 2>/dev/null || true
  [ -n "${STUB_PID:-}" ] && kill "$STUB_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
bad() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

cat >"$TMP/stub-upstream.py" <<'EOF'
import json, os, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def _handle(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n:
            self.rfile.read(n)
        rec = {"method": self.command, "path": self.path,
               "authorization": self.headers.get("Authorization"),
               "x-api-key": self.headers.get("x-api-key")}
        with open(os.environ["STUB_LOG"], "a") as f:
            f.write(json.dumps(rec) + "\n")
        if "sse" in self.path:
            body = b'data: {"chunk":1}\n\ndata: {"chunk":2}\n\ndata: [DONE]\n\n'
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        payload = json.dumps({"ok": True}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
    do_GET = _handle
    do_POST = _handle

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(os.environ["STUB_PORT_FILE"], "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
EOF

wait_file() { # <file>: bounded wait for non-empty
  local _n=0
  while [ ! -s "$1" ]; do
    _n=$((_n + 1))
    [ "$_n" -gt 50 ] && return 1
    sleep 0.1
  done
}

export STUB_LOG="$TMP/stub.log" STUB_PORT_FILE="$TMP/stub.port"
: >"$STUB_LOG"
python3 "$TMP/stub-upstream.py" &
STUB_PID=$!
wait_file "$STUB_PORT_FILE" || { echo "NOT OK: stub upstream did not start"; exit 1; }
STUB_PORT="$(cat "$STUB_PORT_FILE")"

printf '{"testprov":{"type":"api","key":"real-key-xyz"}}' >"$TMP/auth.json"
start_proxy() { # [extra args...]
  python3 "$PROXY" --port-file "$TMP/proxy.port" --token-file "$TMP/proxy.token" \
    --upstream-base "http://127.0.0.1:$STUB_PORT/v1" --auth-file "$TMP/auth.json" \
    --provider testprov "$@" >/dev/null 2>"$TMP/proxy.log" &
  PROXY_PID=$!
  wait_file "$TMP/proxy.port" && wait_file "$TMP/proxy.token"
}
start_proxy || { echo "NOT OK: proxy did not start"; cat "$TMP/proxy.log"; exit 1; }
PROXY_PORT="$(cat "$TMP/proxy.port")"
TOKEN="$(cat "$TMP/proxy.token")"
BASE="http://127.0.0.1:$PROXY_PORT"

# (a) correct token: forwarded, real key injected (both headers), JSON passthrough.
out="$(curl -s -w '\n%{http_code}' -X POST "$BASE/v1/chat/completions" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d '{"model":"m"}')"
if [ "$(printf '%s' "$out" | tail -n 1)" = "200" ] && printf '%s' "$out" | grep -qF '"ok": true'; then
  ok "proxy-forwards-with-token"
else
  bad "proxy-forwards-with-token [$(printf '%s' "$out" | tail -n 1)]"
fi
if grep -qF '"authorization": "Bearer real-key-xyz"' "$STUB_LOG" && grep -qF '"x-api-key": "real-key-xyz"' "$STUB_LOG"; then
  ok "proxy-injects-real-key-both-headers"
else
  bad "proxy-injects-real-key-both-headers"; cat "$STUB_LOG"
fi
# (a2) SSE streaming passthrough.
out="$(curl -s -D "$TMP/sse.hdrs" -X POST "$BASE/v1/sse" -H "Authorization: Bearer $TOKEN" -d '{}')"
if printf '%s' "$out" | grep -qF '"chunk":1' && printf '%s' "$out" | grep -qF '"chunk":2' && printf '%s' "$out" | grep -qF '[DONE]' \
    && grep -qiF 'text/event-stream' "$TMP/sse.hdrs"; then
  ok "proxy-sse-passthrough"
else
  bad "proxy-sse-passthrough"; printf '%s\n' "$out"; cat "$TMP/sse.hdrs"; cat "$TMP/proxy.log"
fi

# (b) wrong token / missing token: 401, upstream not hit again.
_lines_before="$(wc -l <"$STUB_LOG")"
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/v1/chat/completions" -H 'Authorization: Bearer wrong-token' -d '{}')"
code2="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/v1/chat/completions" -d '{}')"
if [ "$code" = "401" ] && [ "$code2" = "401" ] && [ "$(wc -l <"$STUB_LOG")" = "$_lines_before" ]; then
  ok "proxy-wrong-or-missing-token-401-no-forward"
else
  bad "proxy-wrong-or-missing-token-401-no-forward [code=$code code2=$code2]"
fi

# (c) path outside upstream prefix / traversal: not forwarded.
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/other/chat/completions" -H "Authorization: Bearer $TOKEN" -d '{}')"
code2="$(curl -s --path-as-is -o /dev/null -w '%{http_code}' -X POST "$BASE/v1/../secret" -H "Authorization: Bearer $TOKEN" -d '{}')"
if [ "$code" != "200" ] && [ "$code2" != "200" ] && [ "$(wc -l <"$STUB_LOG")" = "$_lines_before" ]; then
  ok "proxy-outside-path-not-forwarded"
else
  bad "proxy-outside-path-not-forwarded [code=$code code2=$code2]"
fi

# (d) oversized body: restart proxy with tiny cap -> 413, upstream not hit.
kill "$PROXY_PID" 2>/dev/null || true
wait "$PROXY_PID" 2>/dev/null || true
rm -f "$TMP/proxy.port" "$TMP/proxy.token"
start_proxy --max-bytes 16 || { echo "NOT OK: proxy restart failed"; cat "$TMP/proxy.log"; exit 1; }
TOKEN="$(cat "$TMP/proxy.token")"
PROXY_PORT="$(cat "$TMP/proxy.port")"
BASE="http://127.0.0.1:$PROXY_PORT"
_lines_before="$(wc -l <"$STUB_LOG")"
code="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/v1/chat/completions" -H "Authorization: Bearer $TOKEN" -d '{"pad":"0123456789abcdef0123456789"}')"
if [ "$code" = "413" ] && [ "$(wc -l <"$STUB_LOG")" = "$_lines_before" ]; then
  ok "proxy-oversized-body-413-no-forward"
else
  bad "proxy-oversized-body-413-no-forward [code=$code]"
fi

echo "---"
echo "passed: $PASS, failed: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
