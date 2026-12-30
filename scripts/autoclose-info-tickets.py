#!/usr/bin/env python3
"""A4: auto-close stale INFO tickets only, after verification. Dry-run default.

Eligible IFF ALL hold (verified twice on --apply: scan + locked re-read):
  * Cat == INFO (never ACTION, REVIEW, or BLOCKED)
  * Status == stale (set by tickets_remind.py after 72h)
  * Answered == "-" (never close an ANSWERED ticket)
  * Closed == "-" (not already closed)
  * Opened parses as "%Y-%m-%d %H:%M" (timestamps are UTC unless
    TICKET_TZ set) and age >= --min-age-hours

Anything else is SKIP with a reason; skips never fail the run.
  * Cat ACTION/BLOCKED/REVIEW -> never-<cat> (A4 never touches them)
  * Status answered/closed/unsent/open -> never-answered / already-closed /
    not-stale (open tickets age in tickets_remind.py first)

Usage:
  autoclose-info-tickets.py [--tickets PATH] [--min-age-hours 72]
    [--now "YYYY-MM-DD HH:MM"] [--apply]

Env/test seams:
  TICKETS_FILE overrides --tickets. --now pins the clock (tests).
"""
from __future__ import annotations

import argparse
import sys
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from ticket_lib import LOCAL_TZ, locked, read_rows, stamp, write_rows  # noqa: E402

DEFAULT_MIN_AGE_HOURS = 72


def parse_opened(value: str) -> datetime | None:
    try:
        return datetime.strptime(value, "%Y-%m-%d %H:%M").replace(tzinfo=LOCAL_TZ)
    except ValueError:
        return None


def parse_now(value: str | None) -> datetime:
    if not value:
        from ticket_lib import now as lib_now
        return lib_now()
    try:
        return datetime.strptime(value, "%Y-%m-%d %H:%M").replace(tzinfo=LOCAL_TZ)
    except ValueError:
        print(f'autoclose-info: FAIL: --now must be "YYYY-MM-DD HH:MM" (got: {value})',
              file=sys.stderr)
        raise SystemExit(1)


def classify(row: dict[str, str], now: datetime, min_age_hours: float) -> tuple[str, str]:
    """Return (decision, reason). decision is CLOSE or SKIP."""
    cat = row.get("Cat", "")
    status = row.get("Status", "")
    if cat != "INFO":
        return ("SKIP", f"never-{cat.lower() or 'unknown-cat'}")
    if status == "answered" or row.get("Answered", "-") != "-":
        return ("SKIP", "never-answered")
    if status == "closed" or row.get("Closed", "-") != "-":
        return ("SKIP", "already-closed")
    if status != "stale":
        return ("SKIP", f"not-stale ({status or 'unknown-status'})")
    opened = parse_opened(row.get("Opened", ""))
    if opened is None:
        return ("SKIP", "bad-opened-date (verification-failed)")
    age_hours = (now - opened).total_seconds() / 3600.0
    if age_hours < min_age_hours:
        return ("SKIP", f"too-young ({age_hours:.1f}h<{min_age_hours:g}h verification-failed)")
    return ("CLOSE", f"stale-info {age_hours:.1f}h verified")


def main() -> None:
    ap = argparse.ArgumentParser(prog="autoclose-info-tickets.py")
    ap.add_argument("--tickets", default=None)
    ap.add_argument("--min-age-hours", type=float, default=DEFAULT_MIN_AGE_HOURS)
    ap.add_argument("--now", default=None, help='"YYYY-MM-DD HH:MM" UTC unless TICKET_TZ set (tests)')
    ap.add_argument("--apply", action="store_true",
                    help="close eligible tickets; default is dry-run")
    args = ap.parse_args()

    import os
    tickets = args.tickets or os.environ.get("TICKETS_FILE") or str(
        Path(__file__).resolve().parents[1] / "TICKETS.json")
    if args.min_age_hours < 0:
        print("autoclose-info: FAIL: --min-age-hours must be >= 0", file=sys.stderr)
        raise SystemExit(1)
    now = parse_now(args.now)

    import ticket_lib
    if Path(tickets) != ticket_lib.TICKETS:
        lock_path = Path(str(tickets) + ".lock")
        rows = _read_custom(tickets)
    else:
        with locked():
            rows = read_rows()
        lock_path = None

    would = []
    for row in rows:
        decision, reason = classify(row, now, args.min_age_hours)
        if decision == "CLOSE":
            would.append((row["Ticket"], reason))
        print(f"autoclose-info: {decision} {row.get('Ticket', '?')} {reason}")

    if not args.apply:
        print(f"autoclose-info: done eligible={len(would)} (dry-run; pass --apply to close)")
        return

    # Verified close: re-read under lock, re-classify, then write.
    if lock_path is not None:
        _apply_custom(str(tickets), lock_path, would, now, args.min_age_hours)
    else:
        with locked():
            current = read_rows()
            by_ticket = {r["Ticket"]: r for r in current}
            closed = 0
            for tid, _ in would:
                row = by_ticket.get(tid)
                if row is None:
                    print(f"autoclose-info: SKIP {tid} gone-on-reread (verification-failed)")
                    continue
                decision, reason = classify(row, now, args.min_age_hours)
                if decision != "CLOSE":
                    print(f"autoclose-info: SKIP {tid} {reason} (reread)")
                    continue
                row["Status"] = "closed"
                row["Closed"] = stamp(now)
                closed += 1
            write_rows(current)
        print(f"autoclose-info: done eligible={len(would)} closed={closed} (--apply)")


def _read_custom(path: str) -> list[dict[str, str]]:
    import ticket_lib
    orig = ticket_lib.TICKETS
    ticket_lib.TICKETS = Path(path)  # type: ignore[assignment]
    try:
        return ticket_lib.read_rows()
    finally:
        ticket_lib.TICKETS = orig


def _apply_custom(path: str, lock_path: Path, would: list[tuple[str, str]],
                   now: datetime, min_age_hours: float) -> None:
    import fcntl
    import ticket_lib
    lock_path.touch(mode=0o600, exist_ok=True)
    with lock_path.open("a+") as fh:
        fcntl.flock(fh, fcntl.LOCK_EX)
        try:
            orig = ticket_lib.TICKETS
            ticket_lib.TICKETS = Path(path)  # type: ignore[assignment]
            try:
                current = ticket_lib.read_rows()
                by_ticket = {r["Ticket"]: r for r in current}
                closed = 0
                for tid, _ in would:
                    row = by_ticket.get(tid)
                    if row is None:
                        print(f"autoclose-info: SKIP {tid} gone-on-reread (verification-failed)")
                        continue
                    decision, reason = classify(row, now, min_age_hours)
                    if decision != "CLOSE":
                        print(f"autoclose-info: SKIP {tid} {reason} (reread)")
                        continue
                    row["Status"] = "closed"
                    row["Closed"] = stamp(now)
                    closed += 1
                ticket_lib.write_rows(current)
            finally:
                ticket_lib.TICKETS = orig
        finally:
            fcntl.flock(fh, fcntl.LOCK_UN)
    print(f"autoclose-info: done eligible={len(would)} closed={closed} (--apply)")


if __name__ == "__main__":
    main()
