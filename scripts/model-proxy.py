#!/usr/bin/env python3
"""Owner-side model API key-injecting proxy (sonnet-audit-2 P2-5, S1-A prototype).

Listens on 127.0.0.1 ephemeral port, writes the port to --port-file and a
per-run ephemeral token to --token-file (0600). The child (opencode under a
dropped unix user, later step) authenticates with the ephemeral token via
provider baseURL override + dummy auth.json; this proxy swaps in the real
provider key read from the owner-side --auth-file and forwards to
--upstream-base. The real key never reaches the child.

Empirical basis (P2-5 step 1, opencode v2.6.7): OPENCODE_CONFIG_CONTENT
provider options.baseURL is honored for opencode-go (POST
<base>/chat/completions and <base>/responses, SSE) and nvidia
(POST <base>/chat/completions); auth.json api key wins for opencode-go,
config options.apiKey wins for nvidia -- wiring sets both to the token.

Stdlib only. Logs method/path/status to stderr only (never headers/body/keys).
Serves until SIGTERM (or parent-pid death when --parent-pid is given).
"""
import argparse
import hmac
import http.client
import json
import os
import secrets
import signal
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

MAX_DEFAULT = 10 * 1024 * 1024


def load_key(auth_file, provider):
    with open(auth_file, encoding="utf-8") as f:
        data = json.load(f)
    entry = data.get(provider) or {}
    key = entry.get("key") or ""
    if not key:
        raise SystemExit(f"model-proxy: no api key for provider {provider!r} in auth file")
    return key


def write_file_0600(path, content):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, content.encode())
    finally:
        os.close(fd)
    os.chmod(path, 0o600)


class Proxy:
    def __init__(self, token, real_key, upstream_base, max_bytes):
        parts = urlsplit(upstream_base)
        loopback_http = parts.scheme == "http" and parts.hostname in ("127.0.0.1", "localhost", "::1")
        if not parts.hostname or not (parts.scheme == "https" or loopback_http):
            raise SystemExit("model-proxy: --upstream-base must be https (http allowed only on loopback, for tests)")
        self.token = token
        self.real_key = real_key
        self.scheme = parts.scheme
        self.host = parts.hostname
        self.port = parts.port or (443 if parts.scheme == "https" else 80)
        self.base_path = parts.path.rstrip("/")
        self.max_bytes = max_bytes

    def token_ok(self, headers):
        supplied = None
        auth = headers.get("Authorization") or ""
        if auth.startswith("Bearer "):
            supplied = auth[7:].strip()
        if not supplied:
            supplied = (headers.get("x-api-key") or "").strip()
        return bool(supplied) and hmac.compare_digest(supplied, self.token)


def make_handler(proxy):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):  # stderr: method/path/status only
            pass

        def _log(self, status):
            sys.stderr.write(f"model-proxy: {self.command} {self.path} {status}\n")
            sys.stderr.flush()

        def _send_json(self, status, obj):
            payload = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(payload)
            self._log(status)

        def _handle(self):
            # Path allowlist: only paths under the upstream base path.
            path_only = urlsplit(self.path).path
            segments = path_only.split("/")
            if (
                self.path.startswith(("http://", "https://"))
                or ".." in segments
                or not (path_only == proxy.base_path or path_only.startswith(proxy.base_path + "/"))
                or path_only == proxy.base_path
            ):
                self._send_json(404, {"error": "not found"})
                return
            if not proxy.token_ok(self.headers):
                self._send_json(401, {"error": "unauthorized"})
                return
            length = 0
            if self.headers.get("Content-Length") is not None:
                try:
                    length = int(self.headers["Content-Length"])
                except ValueError:
                    self._send_json(400, {"error": "bad content-length"})
                    return
            if length > proxy.max_bytes:
                self._send_json(413, {"error": "request too large"})
                return
            body = self.rfile.read(length) if length else b""
            if len(body) > proxy.max_bytes:
                self._send_json(413, {"error": "request too large"})
                return
            headers = {}
            for k, v in self.headers.items():
                if k.lower() in ("authorization", "x-api-key", "host", "content-length", "connection"):
                    continue
                headers[k] = v
            headers["Authorization"] = f"Bearer {proxy.real_key}"
            headers["x-api-key"] = proxy.real_key
            try:
                if proxy.scheme == "https":
                    conn = http.client.HTTPSConnection(proxy.host, proxy.port, timeout=300)
                else:
                    conn = http.client.HTTPConnection(proxy.host, proxy.port, timeout=300)
                conn.request(self.command, self.path, body=body, headers=headers)
                resp = conn.getresponse()
            except Exception:
                self._send_json(502, {"error": "upstream unavailable"})
                return
            try:
                self.send_response(resp.status, resp.reason)
                for k, v in resp.getheaders():
                    if k.lower() in ("transfer-encoding", "connection", "content-length"):
                        continue
                    self.send_header(k, v)
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                while True:
                    chunk = resp.read(8192)
                    if not chunk:
                        break
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                    self.wfile.flush()
                self.wfile.write(b"0\r\n\r\n")
                self.wfile.flush()
                self._log(resp.status)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                conn.close()

        do_GET = _handle
        do_POST = _handle
        do_PUT = _handle
        do_PATCH = _handle
        do_DELETE = _handle
        do_HEAD = _handle

    return Handler


def main():
    ap = argparse.ArgumentParser(description="owner-side model key-injecting proxy (P2-5)")
    ap.add_argument("--port-file", required=True)
    ap.add_argument("--token-file", required=True)
    ap.add_argument("--upstream-base", required=True)
    ap.add_argument("--auth-file", required=True)
    ap.add_argument("--provider", required=True)
    ap.add_argument("--max-bytes", type=int, default=MAX_DEFAULT)
    ap.add_argument("--parent-pid", type=int, default=0)
    args = ap.parse_args()

    real_key = load_key(args.auth_file, args.provider)
    token = secrets.token_hex(16)
    proxy = Proxy(token, real_key, args.upstream_base, args.max_bytes)
    server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(proxy))
    server.daemon_threads = True

    def _term(_sig, _frm):
        os._exit(0)

    signal.signal(signal.SIGTERM, _term)
    signal.signal(signal.SIGINT, _term)

    if args.parent_pid and args.parent_pid > 1:
        def _watchdog():
            while True:
                try:
                    if os.getppid() != args.parent_pid:
                        os._exit(0)
                except Exception:
                    os._exit(0)
                threading.Event().wait(0.25)

        threading.Thread(target=_watchdog, daemon=True).start()

    write_file_0600(args.token_file, token)
    write_file_0600(args.port_file, str(server.server_address[1]))
    sys.stderr.write("model-proxy: listening\n")
    sys.stderr.flush()
    try:
        server.serve_forever(poll_interval=0.25)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
