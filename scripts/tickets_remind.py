#!/usr/bin/env python3
"""Send one 24h reminder and mark 72h tickets stale."""
from __future__ import annotations

from datetime import datetime, timedelta

from ticket_lib import (
    ATHENS, locked, make_envelope, now, read_rows, send, stamp,
    blank_dash, write_rows,
)


def parse_opened(value: str) -> datetime | None:
    try:
        return datetime.strptime(value, "%Y-%m-%d %H:%M").replace(tzinfo=ATHENS)
    except ValueError:
        return None


def envelope_for(row: dict[str, str], reminder: bool) -> dict[str, object]:
    repo = row["Ticket"].split("#", 1)[0]
    summary = blank_dash(row["Summary"])
    if reminder:
        summary = f"Reminder: {summary}"
    return make_envelope(
        row["Cat"], row["Ticket"], repo, blank_dash(row["Branch"]),
        summary, blank_dash(row["Action"]), blank_dash(row["Links"]), "",
    )


def main() -> None:
    with locked():
        rows = read_rows()

    for row in rows:
        status = row["Status"]
        if status == "unsent":
            try:
                data = send(envelope_for(row, reminder=False))
            except Exception as exc:
                print(f"{row['Ticket']} still unsent: {exc}")
                continue
            with locked():
                current = read_rows()
                for item in current:
                    if item["Ticket"] == row["Ticket"]:
                        item["Status"] = "open"
                        item["Msg ID"] = str(data.get("message_id", "-"))
                        break
                write_rows(current)
            print(f"{row['Ticket']} sent")
            continue

        if status != "open":
            continue
        opened = parse_opened(row["Opened"])
        if opened is None:
            print(f"{row['Ticket']} bad Opened; skip")
            continue
        age = now() - opened
        if age >= timedelta(hours=72):
            with locked():
                current = read_rows()
                for item in current:
                    if item["Ticket"] == row["Ticket"]:
                        item["Status"] = "stale"
                        break
                write_rows(current)
            print(f"{row['Ticket']} stale")
            continue
        if age >= timedelta(hours=24) and row["Reminded"] == "-":
            try:
                send(envelope_for(row, reminder=True))
            except Exception as exc:
                print(f"{row['Ticket']} reminder failed: {exc}")
                continue
            with locked():
                current = read_rows()
                for item in current:
                    if item["Ticket"] == row["Ticket"]:
                        item["Reminded"] = stamp()
                        break
                write_rows(current)
            print(f"{row['Ticket']} reminded")


if __name__ == "__main__":
    main()
