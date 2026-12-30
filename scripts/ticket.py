#!/usr/bin/env python3
"""Create/reply/close/list tickets and send them through Windmill."""
from __future__ import annotations

import argparse
import json

from ticket_lib import (
    CATEGORIES, SendFailures, locked, make_envelope, read_rows, send,
    send_counted, stamp, ticket_id, blank_dash, write_rows,
)


def _send_and_mark(category, tid, repo, branch, summary, action, links, deadline):
    """Send one ticket envelope; on success mark its row open (non-INFO).

    Shared by cmd_new/cmd_pr: send failures count via SendFailures and
    exit 1 (row stays unsent for retry); INFO never inserts/marks.
    """
    failures = SendFailures()
    label = "left unsent" if category != "INFO" else "send failed"
    data = send_counted(
        lambda: make_envelope(category, tid, repo, branch, summary,
                              action, links, deadline),
        send, failures, tid, label,
    )
    if data is None:
        raise SystemExit(1)
    if category != "INFO":
        with locked():
            rows = read_rows()
            for row in rows:
                if row["Ticket"] == tid:
                    row["Status"] = "open"
                    row["Msg ID"] = str(data.get("message_id", "-"))
                    break
            write_rows(rows)
    return data


def cmd_new(args) -> None:
    category = args.category.upper()
    if category not in CATEGORIES:
        raise SystemExit(f"category must be one of {sorted(CATEGORIES)}")
    repo = args.repo.strip().lower()
    if not repo or " " in repo:
        raise SystemExit("repo must be one non-space token")
    with locked():
        rows = read_rows()
        tid = ticket_id(repo, rows)
        if category != "INFO":
            rows.append({
                "Ticket": tid, "Cat": category, "Status": "unsent",
                "Opened": stamp(), "Branch": args.branch or "-",
                "Summary": args.summary, "Action": args.action,
                "Links": args.links or "-", "Msg ID": "-",
                "Reminded": "-", "Answered": "-", "Closed": "-",
            })
            write_rows(rows)
    data = _send_and_mark(category, tid, repo, args.branch, args.summary,
                          args.action, args.links, args.deadline)
    print(tid)
    print(json.dumps(data, sort_keys=True))


def find(rows, tid):
    for row in rows:
        if row["Ticket"] == tid:
            return row
    raise SystemExit(f"ticket not found: {tid}")


# Status transition table (reply/close guards — closed never resurrects):
#   reply: open->answered (stamp Answered), answered->answered (re-stamp ok),
#          unsent->REFUSE, closed->REFUSE
#   close: unsent/open/answered->closed (stamp Closed),
#          closed->closed idempotent exit 0, NO re-stamp (first Closed kept)
def cmd_reply(args) -> None:
    with locked():
        rows = read_rows()
        row = find(rows, args.ticket)
        if row["Status"] == "unsent":
            raise SystemExit(
                f"cannot reply to ticket {args.ticket}: status is 'unsent' (not sent)")
        if row["Status"] == "closed":
            raise SystemExit(
                f"cannot reply to ticket {args.ticket}: status is 'closed' (already closed)")
        row["Status"] = "answered"
        row["Answered"] = stamp()
        write_rows(rows)
    print(f"answered {args.ticket}")


def cmd_close(args) -> None:
    with locked():
        rows = read_rows()
        row = find(rows, args.ticket)
        if row["Status"] != "closed":
            row["Status"] = "closed"
            row["Closed"] = stamp()
            write_rows(rows)
    print(f"closed {args.ticket}")


def cmd_pr(args) -> None:
    repo = args.repo.strip().lower()
    if not repo or " " in repo:
        raise SystemExit("repo must be one non-space token")
    if not args.url or not args.url.strip():
        raise SystemExit("pr url must be non-empty (empty url would degenerate dedupe matching)")
    summary = f"PR #{args.number}: {args.title}. {args.context}"
    action = "Review the diff and merge per the repo base branch; CI is the oracle."
    # Atomic dedupe: existence check AND unsent-row insert under ONE
    # locked() acquisition, so concurrent cmd_pr calls for the same URL
    # cannot both insert. Send + mark-open happen after release (second
    # locked(), same pattern as cmd_new via _send_and_mark).
    with locked():
        rows = read_rows()
        existing = next(
            (r for r in rows if args.url in r["Links"] and r["Status"] != "closed"),
            None,
        )
        if existing:
            print(existing["Ticket"])
            return
        tid = ticket_id(repo, rows)
        rows.append({
            "Ticket": tid, "Cat": "ACTION", "Status": "unsent",
            "Opened": stamp(), "Branch": args.branch or "-",
            "Summary": summary, "Action": action,
            "Links": args.url, "Msg ID": "-",
            "Reminded": "-", "Answered": "-", "Closed": "-",
        })
        write_rows(rows)
    data = _send_and_mark("ACTION", tid, repo, args.branch, summary,
                          action, args.url, "")
    print(tid)
    print(json.dumps(data, sort_keys=True))


def cmd_list(args) -> None:
    with locked():
        rows = read_rows()
    for row in rows:
        if args.status and row["Status"] != args.status:
            continue
        print("\t".join(row[f] for f in ("Ticket", "Cat", "Status", "Opened", "Branch", "Summary")))


def cmd_retry(args) -> None:
    with locked():
        rows = read_rows()
        pending = [r for r in rows if r["Status"] == "unsent"]
    failures = SendFailures()
    for row in pending:
        data = send_counted(
            lambda row=row: make_envelope(
                row["Cat"], row["Ticket"], row["Ticket"].split("#", 1)[0],
                blank_dash(row["Branch"]), blank_dash(row["Summary"]),
                blank_dash(row["Action"]), blank_dash(row["Links"]), "",
            ),
            send, failures, row.get("Ticket", "?"), "still unsent",
        )
        if data is None:
            continue
        with locked():
            rows = read_rows()
            for item in rows:
                if item["Ticket"] == row["Ticket"]:
                    item["Status"] = "open"
                    item["Msg ID"] = str(data.get("message_id", "-"))
                    break
            write_rows(rows)
        print(f"{row['Ticket']} sent")
    print(failures.summary())
    if failures.total:
        raise SystemExit(1)


def main() -> None:
    parser = argparse.ArgumentParser(prog="ticket.sh")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("new", help="create and send a ticket")
    p.add_argument("--category", required=True)
    p.add_argument("--repo", required=True)
    p.add_argument("--branch", default="-")
    p.add_argument("--summary", required=True)
    p.add_argument("--action", required=True)
    p.add_argument("--links", default="-")
    p.add_argument("--deadline", default="")
    p.set_defaults(func=cmd_new)

    p = sub.add_parser("reply")
    p.add_argument("ticket")
    p.add_argument("answer", nargs="?", default="")
    p.set_defaults(func=cmd_reply)

    p = sub.add_parser("close")
    p.add_argument("ticket")
    p.set_defaults(func=cmd_close)

    p = sub.add_parser("pr", help="notify an open PR in ACTION")
    p.add_argument("--repo", required=True)
    p.add_argument("--number", required=True)
    p.add_argument("--title", required=True)
    p.add_argument("--url", required=True)
    p.add_argument("--branch", default="-")
    p.add_argument("--context", required=True)
    p.set_defaults(func=cmd_pr)

    p = sub.add_parser("list")
    p.add_argument("--status")
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("retry")
    p.set_defaults(func=cmd_retry)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
