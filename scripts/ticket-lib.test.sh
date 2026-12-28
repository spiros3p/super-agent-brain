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

# 5. JSON storage round-trip: '|', backslash, tab, newline survive exactly.
STORE_TMP="$(mktemp -d /tmp/ticket-lib-store.XXXXXX)"
if TICKET_STORE="$STORE_TMP" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/store.out" 2>&1
import os, pathlib, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
d = pathlib.Path(os.environ["TICKET_STORE"])
ticket_lib.TICKETS = d / "TICKETS.json"
rows = [
  {"Ticket":"a#1","Cat":"ACTION","Status":"open","Opened":"2026-01-01 00:00","Branch":"op\\x|y","Summary":"run a | b \\ c\ttab\nline2","Action":"go | now","Links":"https://example.test/?a=1|b=2","Msg ID":"-","Reminded":"-","Answered":"-","Closed":"-"},
  {"Ticket":"b#2","Cat":"ACTION","Status":"open","Opened":"2026-01-01 00:00","Branch":"-","Summary":"plain","Action":"go","Links":"-","Msg ID":"-","Reminded":"-","Answered":"-","Closed":"-"},
]
ticket_lib.write_rows(rows)
back = ticket_lib.read_rows()
assert [r["Ticket"] for r in back] == ["a#1", "b#2"], back
assert back[0]["Summary"] == rows[0]["Summary"], back[0]
assert back[0]["Branch"] == "op\\x|y", back[0]
assert back[0]["Links"] == rows[0]["Links"], back[0]
# Migration: remove JSON, drop legacy markdown with escaped pipe; read migrates.
(d / "TICKETS.json").unlink()
(d / "TICKETS.md").write_text(
  "# TICKETS.md - legacy\n\n"
  "| Ticket | Cat | Status | Opened | Branch | Summary | Action | Links | Msg ID | Reminded | Answered | Closed |\n"
  "|---|---|---|---|---|---|---|---|---|---|---|---|\n"
  "| a#1 | ACTION | open | 2026-01-01 00:00 | - | run a \\| b | go | - | - | - | - | - |\n"
  "| b#2 | ACTION | open | 2026-01-01 00:00 | - | plain | go | - | - | - | - | - |\n")
mig = ticket_lib.read_rows()
assert [r["Ticket"] for r in mig] == ["a#1", "b#2"], mig
assert mig[0]["Summary"] == "run a | b", mig[0]
assert (d / "TICKETS.json").exists(), "migration did not write JSON"
assert (d / "TICKETS.md").exists(), "migration must not delete legacy file"
print("json round-trip + legacy migration ok")
PY
then
  ok "json storage round-trip + legacy migration"
else
  not_ok "json storage round-trip + legacy migration"; cat "$TMP/store.out"
fi
rm -rf "$STORE_TMP"

# 6. Corrupt TICKETS.json: quarantined (preserved verbatim, never deleted),
#    loud exit 1, and no silent empty rewrite of the store.
CORRUPT_TMP="$(mktemp -d /tmp/ticket-lib-corrupt.XXXXXX)"
printf '{"Ticket": "truncated' >"$CORRUPT_TMP/TICKETS.json"
if TICKET_STORE="$CORRUPT_TMP" LIBDIR="$HERE" python3 - <<'PY' >"$TMP/corrupt.out" 2>"$TMP/corrupt.err"
import os, pathlib, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
d = pathlib.Path(os.environ["TICKET_STORE"])
ticket_lib.TICKETS = d / "TICKETS.json"
try:
    ticket_lib.read_rows()
except SystemExit as exc:
    assert exc.code == 1, exc.code
else:
    raise SystemExit("read_rows should have exited 1 on corrupt JSON")
assert not (d / "TICKETS.json").exists(), "corrupt file must be quarantined away, not rewritten empty"
quarantined = sorted(d.glob("TICKETS.json.corrupt-*"))
assert len(quarantined) == 1, [p.name for p in d.iterdir()]
assert len(list(d.iterdir())) == 1, [p.name for p in d.iterdir()]
assert quarantined[0].read_text() == '{"Ticket": "truncated', "quarantined content must be preserved verbatim"
# Dict without a 'tickets' key is a non-list top level: quarantine it too —
# reading it as [] would let the next write silently erase the object.
(d / "TICKETS.json").write_text('{"foo": "bar"}')
try:
    ticket_lib.read_rows()
except SystemExit as exc:
    assert exc.code == 1, exc.code
else:
    raise SystemExit("dict-without-tickets should have exited 1")
qs = sorted(d.glob("TICKETS.json.corrupt-*"))
assert len(qs) == 2 and any(p.read_text() == '{"foo": "bar"}' for p in qs), [p.name for p in qs]
# Rename failure: corrupt file stays in place, still exit 1, message names it.
import contextlib, io
(d / "TICKETS.json").write_text('{"Ticket": "truncated')
orig_rename = pathlib.Path.rename
def _boom(self, target):
    raise OSError("forced rename failure")
pathlib.Path.rename = _boom
err = io.StringIO()
try:
    with contextlib.redirect_stderr(err):
        try:
            ticket_lib.read_rows()
        except SystemExit as exc:
            assert exc.code == 1, exc.code
        else:
            raise SystemExit("rename failure should have exited 1")
finally:
    pathlib.Path.rename = orig_rename
assert "quarantine rename failed" in err.getvalue(), err.getvalue()
assert (d / "TICKETS.json").read_text() == '{"Ticket": "truncated', "unrenamed corrupt file must stay in place"
# Valid dict-with-tickets shape still reads normally after the .get change.
(d / "TICKETS.json").write_text('{"tickets": [{"Ticket": "x#1", "Summary": "hi"}]}')
rows = ticket_lib.read_rows()
assert [r["Ticket"] for r in rows] == ["x#1"], rows
assert len(list(d.glob("TICKETS.json.corrupt-*"))) == 2
print("corrupt json quarantined + loud exit ok")
PY
then
  if grep -qF "corrupt" "$TMP/corrupt.err" && grep -qF "quarantined" "$TMP/corrupt.err"; then
    ok "corrupt TICKETS.json quarantined with loud failure"
  else
    not_ok "corrupt TICKETS.json quarantined with loud failure (stderr)"; cat "$TMP/corrupt.err"
  fi
else
  not_ok "corrupt TICKETS.json quarantined with loud failure"; cat "$TMP/corrupt.out"; cat "$TMP/corrupt.err"
fi
rm -rf "$CORRUPT_TMP"

# 7. Env-as-data shared fixtures (scripts/env-fixtures/, same files asserted
#    by env-lib.test.sh shell side): good values intact/unexpanded, bad lines
#    rejected with line+key only, setdefault precedence preserved, and the
#    notify-token reader uses the same validated parser.
FIXDIR="$HERE/env-fixtures"
if LIBDIR="$HERE" FIXDIR="$FIXDIR" python3 - <<'PY' >"$TMP/envdata.out" 2>&1; then
import os, pathlib, sys
sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
fix = pathlib.Path(os.environ["FIXDIR"])
for k in ("PLAIN","EXPORTED","DOUBLE_QUOTED","SINGLE_QUOTED","EQUALS_VALUE",
          "EMPTY_VALUE","LITERAL_DOLLAR","BRACED","UNBALANCED","CRLF_LINE",
          "QUOTED_CRLF","NO_FINAL_NEWLINE","SKIPPED_LEADING"):
    os.environ.pop(k, None)
vals = ticket_lib._parse_env_file(fix / "good.fixture")
assert vals == {
    "PLAIN": "plain-value", "EXPORTED": "exported-value",
    "DOUBLE_QUOTED": "hello world", "SINGLE_QUOTED": "single quoted",
    "EQUALS_VALUE": "a=b=c", "EMPTY_VALUE": "", "LITERAL_DOLLAR": "$100",
    "BRACED": "${HOME}", "UNBALANCED": '"unterminated',
    "CRLF_LINE": "crlf-value", "QUOTED_CRLF": "crlf quoted",
    "NO_FINAL_NEWLINE": "tail",
}, vals
assert "SKIPPED_LEADING" not in vals, vals
# setdefault precedence: preset env wins over file via _load_file.
os.environ["PLAIN"] = "preset-plain"
ticket_lib._load_file(fix / "good.fixture")
assert os.environ["PLAIN"] == "preset-plain"
assert os.environ["DOUBLE_QUOTED"] == "hello world"
del os.environ["PLAIN"]
# Bad fixtures: ValueError names line 2 + key, never the value.
for name, key, leak in [
    ("bad-substitution.fixture", "BAD_SUB", "touch env-lib-pwned-marker"),
    ("bad-backtick.fixture", "BAD_BT", "touch env-lib-pwned-marker"),
    ("bad-key-space.fixture", "BAD KEY", "value-marker-space"),
    ("bad-key-digit.fixture", "1BAD", "value-marker-digit"),
]:
    try:
        ticket_lib._parse_env_file(fix / name)
    except ValueError as exc:
        msg = str(exc)
        assert "line 2" in msg, msg
        assert key in msg, msg
        assert leak not in msg, msg
    else:
        raise SystemExit(f"{name} should have raised ValueError")
# Parser parity (shared fixtures, mirrored by env-lib.test.sh 3b):
# file-internal duplicates last-wins; lone CR is data, not a separator
# (lines split on LF only, one trailing CR stripped per line).
dup = ticket_lib._parse_env_file(fix / "duplicate.fixture")
assert dup == {"PARITY_DUP": "second-value"}, dup
lonecr = ticket_lib._parse_env_file(fix / "lone-cr.fixture")
assert lonecr == {"LONE_CR_VALUE": "before\rafter",
                  "LONE_CR_NEXT": "next-value"}, lonecr
# Environ precedence stays python-side setdefault (intentional divergence
# from shell loaders, where the file wins): preset wins even over the
# file's last duplicate value.
os.environ["PARITY_DUP"] = "preset-value"
ticket_lib._load_file(fix / "duplicate.fixture")
assert os.environ["PARITY_DUP"] == "preset-value"
del os.environ["PARITY_DUP"]
# Folded notify-token parse: quoted token read via the same parser; a
# leading-space token line is skipped by the parser (not read).
import tempfile
with tempfile.TemporaryDirectory() as td:
    p = pathlib.Path(td) / "windmill.env"
    p.write_text(' WM_NOTIFY_TOKEN=leading-space-skipped\nWM_NOTIFY_TOKEN="quoted notify token"\n')
    ticket_lib.WINDMILL_ENV = p
    for k in ("NOTIFY_TOKEN", "WM_NOTIFY_TOKEN"):
        os.environ.pop(k, None)
    assert ticket_lib._read_notify_token() == "quoted notify token"
print("env-as-data shared fixtures ok")
PY
  ok "env-as-data shared fixtures (python mirror)"
else
  not_ok "env-as-data shared fixtures (python mirror)"; cat "$TMP/envdata.out"
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
