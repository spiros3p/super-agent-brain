#!/usr/bin/env bash
# Offline tests for scripts/tickets_remind.py: unsent->open transition,
# one 24h reminder (idempotent), 72h stale transition, answered/closed
# tickets get nothing. Temp TICKETS.json + stubbed send(); no network.
# Run: bash scripts/tickets-remind.test.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d /tmp/tickets-remind-test.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

PASS=0; FAIL_COUNT=0
ok() { echo "ok: $1"; PASS=$((PASS+1)); }
not_ok() { echo "NOT OK: $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

if TICKET_STORE="$TMP" LIBDIR="$HERE" TICKET_TZ=UTC python3 - <<'PY' >"$TMP/run.out" 2>&1
import os, pathlib, sys
from datetime import timedelta

sys.path.insert(0, os.environ.get("LIBDIR", "."))
import ticket_lib
import tickets_remind

d = pathlib.Path(os.environ["TICKET_STORE"])
ticket_lib.TICKETS = d / "TICKETS.json"
ticket_lib.LOCK = d / "TICKETS.json.lock"

base_now = ticket_lib.now()

def opened(hours_ago):
    return (base_now - timedelta(hours=hours_ago)).strftime("%Y-%m-%d %H:%M")

def row(ticket, status, hours_ago, reminded="-"):
    return {
        "Ticket": ticket, "Cat": "ACTION", "Status": status,
        "Opened": opened(hours_ago), "Branch": "-", "Summary": f"do {ticket}",
        "Action": "go", "Links": "-", "Msg ID": "-", "Reminded": reminded,
        "Answered": "-", "Closed": "-",
    }

rows = [
    row("acme/app#unsent1", "unsent", 1),
    row("acme/app#open24", "open", 25),
    row("acme/app#openrem", "open", 30, reminded="2026-01-01 00:00"),
    row("acme/app#stale72", "open", 73),
    row("acme/app#fresh", "open", 2),
    row("acme/app#answered1", "answered", 100),
    row("acme/app#closed1", "closed", 100),
]
ticket_lib.write_rows(rows)

sent = []
def stub_send(envelope):
    sent.append(envelope)
    return {"sent": True, "message_id": "msg-123"}
tickets_remind.send = stub_send

def by_ticket(ticket):
    return {r["Ticket"]: r for r in ticket_lib.read_rows()}[ticket]

def sends_for(ticket):
    return [e for e in sent if e["ticket"] == ticket]

# Run 1: unsent->open, one 24h reminder, 72h stale; rest untouched.
tickets_remind.main()
after = by_ticket("acme/app#unsent1")
assert after["Status"] == "open", after
assert after["Msg ID"] == "msg-123", after
assert len(sends_for("acme/app#unsent1")) == 1
assert not sends_for("acme/app#unsent1")[0]["summary"].startswith("Reminder:"), sends_for("acme/app#unsent1")

assert len(sends_for("acme/app#open24")) == 1, sends_for("acme/app#open24")
assert sends_for("acme/app#open24")[0]["summary"].startswith("Reminder: ")
reminded_row = by_ticket("acme/app#open24")
assert reminded_row["Reminded"] != "-", reminded_row
assert reminded_row["Status"] == "open", reminded_row

assert by_ticket("acme/app#stale72")["Status"] == "stale"
assert sends_for("acme/app#stale72") == [], sends_for("acme/app#stale72")

for untouched, want_status in (
    ("acme/app#openrem", "open"), ("acme/app#fresh", "open"),
    ("acme/app#answered1", "answered"), ("acme/app#closed1", "closed"),
):
    r = by_ticket(untouched)
    assert r["Status"] == want_status, r
    assert sends_for(untouched) == [], (untouched, sends_for(untouched))
assert by_ticket("acme/app#openrem")["Reminded"] == "2026-01-01 00:00"

total_after_run1 = len(sent)
assert total_after_run1 == 2, sent

# Run 2: idempotent — Reminded stamped, nothing re-sent, no state drift.
tickets_remind.main()
assert len(sent) == total_after_run1, sent
assert by_ticket("acme/app#unsent1")["Status"] == "open"
assert by_ticket("acme/app#open24")["Reminded"] == reminded_row["Reminded"]
assert by_ticket("acme/app#stale72")["Status"] == "stale"

print("tickets_remind transitions ok")
PY
then
  ok "unsent->open, one 24h reminder (idempotent), 72h stale, answered/closed untouched"
else
  not_ok "unsent->open, one 24h reminder (idempotent), 72h stale, answered/closed untouched"
  cat "$TMP/run.out"
fi

echo "---"
echo "passed: $PASS, failed expectations: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
