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
TICKETS = ROOT / "TICKETS.md"
LOCK = ROOT / "TICKETS.md.lock"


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


def _load_file(path: Path) -> None:
    if path.exists():
        for raw in path.read_text().splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            os.environ.setdefault(key, value)


def load_env() -> None:
    _load_file(AGENT_ENV)


def _read_notify_token() -> str:
    token = os.environ.get("NOTIFY_TOKEN", "") or os.environ.get("WM_NOTIFY_TOKEN", "")
    if token:
        return token
    try:
        text = WINDMILL_ENV.read_text()
    except OSError:
        return ""
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        if key.strip() == "WM_NOTIFY_TOKEN":
            return value.strip()
    return ""


def now() -> datetime:
    return datetime.now(DEFAULT_TZ)


def stamp(dt: datetime | None = None) -> str:
    return (dt or now()).strftime("%Y-%m-%d %H:%M")


def escape(value: str | None) -> str:
    if value is None or value == "":
        return "-"
    return str(value).replace("\\", "\\\\").replace("|", "\\|").replace("\n", " ")


def unescape(value: str) -> str:
    if value == "-":
        return ""
    return value.replace("\\|", "|").replace("\\\\", "\\")


@contextlib.contextmanager
def locked():
    LOCK.touch(mode=0o600, exist_ok=True)
    with LOCK.open("a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)


def read_rows() -> list[dict[str, str]]:
    if not TICKETS.exists():
        return []
    rows: list[dict[str, str]] = []
    for line in TICKETS.read_text().splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) != len(FIELDS) or cells[0] in ("Ticket", "---"):
            continue
        if all(set(c) <= {"-"} for c in cells):
            continue
        rows.append(dict(zip(FIELDS, cells)))
    return rows


def write_rows(rows: list[dict[str, str]]) -> None:
    out = ["# TICKETS.md - Outbound notification ticket index (gitignored, operational state)\n\n", HEADER]
    for row in rows:
        out.append("| " + " | ".join(escape(row.get(f, "-")) for f in FIELDS) + " |\n")
    TICKETS.write_text("".join(out))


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
