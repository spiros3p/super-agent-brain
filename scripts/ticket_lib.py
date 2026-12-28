"""Ticket index and outbound webhook/Windmill notify helpers. No third-party deps."""
from __future__ import annotations

import contextlib
import fcntl
import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

ROOT = Path(__file__).resolve().parents[1]
TICKETS = ROOT / "TICKETS.json"
LOCK = ROOT / "TICKETS.json.lock"


def _workspace_slug() -> str:
    slug = os.environ.get("WORKSPACE_SLUG", "").strip()
    if slug:
        return slug
    conf = ROOT / "scripts" / "workspace.conf"
    if conf.exists():
        for line in conf.read_text().splitlines():
            m = re.match(r"^\s*#\s*WORKSPACE_SLUG\s*=\s*(\S+)", line)
            if m:
                return m.group(1)
    return ROOT.name


WORKSPACE_SLUG = _workspace_slug()
AGENT_ENV = Path(os.environ.get("AGENT_ENV_FILE", str(Path.home() / ".config" / WORKSPACE_SLUG / "agent.env")))
WINDMILL_ENV = Path(os.environ.get("WINDMILL_ENV_FILE", str(Path.home() / ".config" / WORKSPACE_SLUG / "windmill.env")))
DEFAULT_TZ = ZoneInfo(os.environ.get("TICKET_TZ", "UTC"))
ATHENS = DEFAULT_TZ
CATEGORIES = {"ACTION", "REVIEW", "BLOCKED", "INFO"}
FIELDS = [
    "Ticket", "Cat", "Status", "Opened", "Branch", "Summary",
    "Action", "Links", "Msg ID", "Reminded", "Answered", "Closed",
]
HEADER = "| " + " | ".join(FIELDS) + " |\n|" + "---|" * len(FIELDS) + "\n"


_ENV_KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def _parse_env_file(path: Path) -> dict[str, str]:
    """Parse an env file as data (mirror of scripts/env-lib.sh load_env_file).

    Canonical rules (see env-lib.sh header): skip blank/leading-space and
    comment lines; strip one optional "export " prefix; key must match
    ^[A-Za-z_][A-Za-z0-9_]*$; split at the first '=' only; strip one
    trailing CR; strip one matching outer quote layer iff first+last chars
    match (unbalanced quotes stay literal); reject values containing "$("
    or a backtick (literal dollars and ${...} text pass unexpanded).
    Lines split on LF only (a lone CR is data, not a separator); the
    last occurrence of a duplicate key in the file wins.
    Environ precedence (intentional divergence from env-lib.sh, pinned
    by ticket-lib tests): this parser returns the file's last-wins dict,
    but _load_file applies it via setdefault, so a pre-existing environ
    value wins over the file. Shell loaders instead let the file win
    (gh-agent.env must override the harness env).
    Raises ValueError naming line number + key only, never the value.
    Caller decides whether a missing file is ok (see _load_file).
    """
    parsed: dict[str, str] = {}
    # read_bytes+decode avoids text-mode universal-newline translation
    # (which would turn a lone CR into a line boundary); split("\n")
    # mirrors the shell LF-only read.
    for lineno, raw in enumerate(path.read_bytes().decode().split("\n"), start=1):
        line = raw[:-1] if raw.endswith("\r") else raw
        if not line or line[0] in (" ", "\t") or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export "):]
        if "=" not in line:
            raise ValueError(f"env file {path} line {lineno}: missing '=' (no key)")
        key, value = line.split("=", 1)
        if not _ENV_KEY_RE.match(key):
            raise ValueError(f"env file {path} line {lineno}: invalid key {key!r}")
        if "$(" in value or "`" in value:
            raise ValueError(
                f"env file {path} line {lineno}: key {key}: "
                "value contains command substitution or backtick"
            )
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        parsed[key] = value  # file-internal duplicates: last wins
    return parsed


def _load_file(path: Path) -> None:
    if path.exists():
        for key, value in _parse_env_file(path).items():
            os.environ.setdefault(key, value)


def load_env() -> None:
    _load_file(AGENT_ENV)


def _read_notify_token() -> str:
    token = os.environ.get("NOTIFY_TOKEN", "") or os.environ.get("WM_NOTIFY_TOKEN", "")
    if token:
        return token
    if not WINDMILL_ENV.exists():
        return ""
    return _parse_env_file(WINDMILL_ENV).get("WM_NOTIFY_TOKEN", "")


def now() -> datetime:
    return datetime.now(DEFAULT_TZ)


def stamp(dt: datetime | None = None) -> str:
    return (dt or now()).strftime("%Y-%m-%d %H:%M")


def escape(value: str | None) -> str:
    """Legacy markdown cell escaping. Only used when writing a non-JSON path."""
    if value is None or value == "":
        return "-"
    return str(value).replace("\\", "\\\\").replace("|", "\\|").replace("\n", " ")


def blank_dash(value: str) -> str:
    """JSON rows store '-' for empty; envelopes want ''."""
    return "" if value == "-" else value


def _legacy_split_row(line: str) -> list[str]:
    """Split a markdown table row on unescaped '|', unescaping each cell."""
    body = line.strip()
    if body.startswith("|"):
        body = body[1:]
    if body.endswith("|") and not body.endswith("\\|"):
        body = body[:-1]
    cells: list[str] = []
    cur: list[str] = []
    i = 0
    while i < len(body):
        ch = body[i]
        if ch == "\\" and i + 1 < len(body) and body[i + 1] in ("|", "\\"):
            cur.append(body[i + 1])
            i += 2
            continue
        if ch == "|":
            cells.append("".join(cur).strip())
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    cells.append("".join(cur).strip())
    return cells


@contextlib.contextmanager
def locked():
    LOCK.touch(mode=0o600, exist_ok=True)
    with LOCK.open("a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


def _normalize_row(row: dict) -> dict[str, str]:
    return {f: (str(row.get(f, "-")) if row.get(f) not in (None, "") else "-") for f in FIELDS}


def _read_legacy(path: Path) -> list[dict[str, str]]:
    rows: list[dict[str, str]] = []
    for line in path.read_text().splitlines():
        if not line.startswith("|"):
            continue
        cells = _legacy_split_row(line)
        if len(cells) != len(FIELDS) or cells[0] in ("Ticket", "---"):
            continue
        if all(set(c) <= {"-"} for c in cells):
            continue
        rows.append(dict(zip(FIELDS, cells)))
    return rows


def _quarantine_corrupt(exc: Exception) -> None:
    """Rename a corrupt TICKETS.json aside (never delete) and fail loudly.

    Never returns: callers must not fall through to an empty row list or a
    rewrite, which would silently erase the ticket index.
    """
    stamp = now().strftime("%Y%m%dT%H%M%S%f")
    dest = TICKETS.parent / f"{TICKETS.name}.corrupt-{stamp}"
    try:
        TICKETS.rename(dest)
        where = f"quarantined to {dest}"
    except OSError as ren_exc:
        where = f"quarantine rename failed ({ren_exc})"
    print(
        f"ticket_lib: corrupt {TICKETS} ({exc}); {where}; "
        "refusing to guess ticket state — fix the file and retry",
        file=sys.stderr,
    )
    raise SystemExit(1)


def read_rows() -> list[dict[str, str]]:
    if TICKETS.suffix == ".json":
        if TICKETS.exists():
            try:
                data = json.loads(TICKETS.read_text())
            except (json.JSONDecodeError, UnicodeDecodeError) as exc:
                _quarantine_corrupt(exc)
            if isinstance(data, dict):
                # Missing key -> None -> quarantined below as non-list: a dict
                # without 'tickets' must never read as a silent empty store.
                data = data.get("tickets", None)
            if not isinstance(data, list):
                _quarantine_corrupt(ValueError(
                    f"top-level JSON is {type(data).__name__}, expected list or dict with a tickets list"))
            return [_normalize_row(r) for r in data if isinstance(r, dict)]
        # One-time migration: legacy markdown index next to the JSON path.
        legacy = TICKETS.parent / "TICKETS.md"
        if legacy.exists():
            rows = _read_legacy(legacy)
            write_rows(rows)
            return rows
        return []
    # Non-JSON path (tests / explicit --tickets file): legacy markdown format,
    # now parsed escape-aware so '|' in a cell no longer drops the row.
    if not TICKETS.exists():
        return []
    return _read_legacy(TICKETS)


def write_rows(rows: list[dict[str, str]]) -> None:
    normalized = [_normalize_row(r) for r in rows]
    if TICKETS.suffix != ".json":
        out = ["# TICKETS.md - Outbound notification ticket index (gitignored, operational state)\n\n", HEADER]
        for row in normalized:
            out.append("| " + " | ".join(escape(row.get(f, "-")) for f in FIELDS) + " |\n")
        TICKETS.write_text("".join(out))
        return
    tmp = TICKETS.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(normalized, ensure_ascii=False, indent=2) + "\n")
    os.replace(tmp, TICKETS)


def ticket_id(repo: str, rows: list[dict[str, str]]) -> str:
    base = f"{repo.lower()}#{now().strftime('%Y%m%d%H%M')}"
    existing = {r["Ticket"] for r in rows if r["Ticket"].startswith(base)}
    if base not in existing:
        return base
    n = 2
    while f"{base}-{n}" in existing:
        n += 1
    return f"{base}-{n}"


def send(envelope: dict[str, object]) -> dict[str, object]:
    load_env()
    notify_url = os.environ.get("NOTIFY_WEBHOOK_URL", "").strip()
    base = os.environ.get("WM_BASE_URL", "").rstrip("/")
    wm_workspace = os.environ.get("WM_DEV_WORKSPACE", f"{WORKSPACE_SLUG}-dev")
    token = _read_notify_token()
    if not notify_url:
        if not base:
            return {"sent": True, "mode": "local", "message_id": "-"}
        if not token:
            raise RuntimeError(
                "WM_BASE_URL is set but no notify token: set WM_NOTIFY_TOKEN "
                "(or NOTIFY_TOKEN), optionally in "
                f"~/.config/{WORKSPACE_SLUG}/windmill.env "
                "(script-scoped token for notify runs)"
            )
        notify_url = f"{base}/api/w/{wm_workspace}/jobs/run_wait_result/p/f/ops/notify/send"
    body = json.dumps(envelope).encode()
    headers = {
        "Content-Type": "application/json",
        "User-Agent": f"Mozilla/5.0 (compatible; {WORKSPACE_SLUG}-ticket/1.0)",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(
        notify_url,
        data=body,
        headers=headers,
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as res:
            data = json.loads(res.read().decode())
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")[:300]
        raise RuntimeError(f"notify HTTP {exc.code}: {detail}") from exc
    except urllib.error.URLError as exc:
        raise RuntimeError(f"notify unreachable: {exc.reason}") from exc
    if not isinstance(data, dict) or not data.get("sent"):
        raise RuntimeError(f"notify returned {data}")
    return data


# Send-failure classification (audit-p0 B4): transport = send-layer failures
# (HTTPError is a URLError is an OSError; TimeoutError is an OSError;
# RuntimeError is how send() normalizes HTTP/URLError, not-sent replies and
# a missing notify token). Data = ticket-row handling (JSONDecodeError is a
# ValueError; KeyError/TypeError from row fields / envelope encoding).
TRANSPORT_EXCEPTIONS = (urllib.error.URLError, TimeoutError, OSError, RuntimeError)
DATA_EXCEPTIONS = (ValueError, KeyError, TypeError)


def classify_send_error(exc: BaseException) -> str:
    """Return 'transport' or 'data' for a send-attempt exception."""
    if isinstance(exc, TRANSPORT_EXCEPTIONS):
        return "transport"
    if isinstance(exc, DATA_EXCEPTIONS):
        return "data"
    return "transport"  # unknown: send() normalizes its failures; assume send-layer


class SendFailures:
    """Counts failed send attempts by class. Summary format (stable,
    digest-readable): 'sends failed=N (transport=T data=D)'."""

    def __init__(self) -> None:
        self.transport = 0
        self.data = 0

    @property
    def total(self) -> int:
        return self.transport + self.data

    def record(self, exc: BaseException) -> str:
        kind = classify_send_error(exc)
        if kind == "transport":
            self.transport += 1
        else:
            self.data += 1
        return kind

    def summary(self) -> str:
        return f"sends failed={self.total} (transport={self.transport} data={self.data})"


def send_counted(build_envelope, send_fn, failures: SendFailures, ticket: str, label: str):
    """Build the envelope and make one send attempt. On a classified failure:
    record it, print '<ticket> <label>: <kind> (<ExcType>): <exc>' to stderr
    (ticket id + error class only, never the envelope payload), return None.
    On success return send_fn's data dict."""
    try:
        envelope = build_envelope()
    except DATA_EXCEPTIONS as exc:
        kind = failures.record(exc)
        print(f"{ticket} {label}: {kind} ({type(exc).__name__}): {exc}", file=sys.stderr)
        return None
    try:
        return send_fn(envelope)
    except TRANSPORT_EXCEPTIONS as exc:
        kind = failures.record(exc)
        print(f"{ticket} {label}: {kind} ({type(exc).__name__}): {exc}", file=sys.stderr)
        return None
    except DATA_EXCEPTIONS as exc:
        kind = failures.record(exc)
        print(f"{ticket} {label}: {kind} ({type(exc).__name__}): {exc}", file=sys.stderr)
        return None


def make_envelope(
    category: str, ticket: str, repo: str, branch: str,
    summary: str, action: str, links: str, deadline: str,
) -> dict[str, object]:
    return {
        "category": category,
        "ticket": ticket,
        "repo": repo,
        "branch": branch or None,
        "summary": summary,
        "action": action,
        "links": links or None,
        "deadline": deadline or None,
    }


def fail(message: str) -> None:
    print(message, file=sys.stderr)
    raise SystemExit(1)
