"""Offline pytest suite for ticket_lib / ticket / tickets_remind (audit-p0 B4).

Covers: load_env parity vs env-lib rules (shared scripts/env-fixtures/),
reminder pure helpers, and failed-send classification/counting/exit codes.
All sends stubbed; no network.
"""

import http.client
import io
import json
import types
import urllib.error
from datetime import datetime, timedelta
from pathlib import Path

import pytest

import ticket
import ticket_lib
import tickets_remind

FIXTURES = Path(__file__).resolve().parents[1] / "env-fixtures"

FULL_ROW = {
    "Cat": "ACTION", "Branch": "-", "Summary": "do it", "Action": "go",
    "Links": "-", "Msg ID": "-", "Reminded": "-", "Answered": "-", "Closed": "-",
}


def full_row(ticket_id, status, opened="2026-01-01 00:00", **overrides):
    row = dict(FULL_ROW, Ticket=ticket_id, Status=status, Opened=opened)
    row.update(overrides)
    return row


# --- load_env parity (shared fixtures with scripts/env-lib.test.sh) ---

def test_good_fixture_values_quote_strip_and_no_expansion():
    vals = ticket_lib._parse_env_file(FIXTURES / "good.fixture")
    assert vals == {
        "PLAIN": "plain-value",
        "EXPORTED": "exported-value",
        "DOUBLE_QUOTED": "hello world",  # one matching quote layer stripped
        "SINGLE_QUOTED": "single quoted",
        "EQUALS_VALUE": "a=b=c",  # split at first '=' only
        "EMPTY_VALUE": "",
        "LITERAL_DOLLAR": "$100",  # literal dollar passes unexpanded
        "BRACED": "${HOME}",  # ${...} text passes unexpanded
        "UNBALANCED": '"unterminated',  # unbalanced quotes stay literal
        "CRLF_LINE": "crlf-value",
        "QUOTED_CRLF": "crlf quoted",
        "NO_FINAL_NEWLINE": "tail",
    }
    assert "SKIPPED_LEADING" not in vals  # leading-space line skipped


def test_duplicate_key_last_wins():
    assert ticket_lib._parse_env_file(FIXTURES / "duplicate.fixture") == {"PARITY_DUP": "second-value"}


def test_lone_cr_is_data_not_separator():
    assert ticket_lib._parse_env_file(FIXTURES / "lone-cr.fixture") == {
        "LONE_CR_VALUE": "before\rafter",
        "LONE_CR_NEXT": "next-value",
    }


@pytest.mark.parametrize("name,key,leak", [
    ("bad-substitution.fixture", "BAD_SUB", "touch env-lib-pwned-marker"),
    ("bad-backtick.fixture", "BAD_BT", "touch env-lib-pwned-marker"),
    ("bad-key-space.fixture", "BAD KEY", "value-marker-space"),
    ("bad-key-digit.fixture", "1BAD", "value-marker-digit"),
])
def test_bad_fixtures_rejected_line_and_key_only(name, key, leak):
    with pytest.raises(ValueError) as excinfo:
        ticket_lib._parse_env_file(FIXTURES / name)
    msg = str(excinfo.value)
    assert "line 2" in msg
    assert key in msg
    assert leak not in msg  # never the value


def test_load_env_preset_environ_wins_over_file(monkeypatch):
    monkeypatch.setattr(ticket_lib, "AGENT_ENV", FIXTURES / "good.fixture")
    monkeypatch.setenv("PLAIN", "preset-plain")
    monkeypatch.delenv("DOUBLE_QUOTED", raising=False)
    ticket_lib.load_env()
    assert ticket_lib.os.environ["PLAIN"] == "preset-plain"  # setdefault precedence
    assert ticket_lib.os.environ["DOUBLE_QUOTED"] == "hello world"


# --- send-failure classification + counting ---

@pytest.mark.parametrize("exc,kind", [
    (urllib.error.URLError("down"), "transport"),
    (urllib.error.HTTPError("https://x", 500, "err", {}, io.BytesIO(b"boom")), "transport"),
    (TimeoutError("timed out"), "transport"),
    (OSError("conn reset"), "transport"),
    (RuntimeError("notify HTTP 500"), "transport"),  # how send() normalizes transport
    (ValueError("bad row"), "data"),
    (json.JSONDecodeError("bad", "doc", 0), "data"),  # JSONDecodeError ⊂ ValueError
    (KeyError("Ticket"), "data"),
    (TypeError("unserializable"), "data"),
])
def test_classify_send_error(exc, kind):
    assert ticket_lib.classify_send_error(exc) == kind


def test_send_failures_counting_and_summary_format():
    failures = ticket_lib.SendFailures()
    assert failures.summary() == "sends failed=0 (transport=0 data=0)"
    assert failures.record(urllib.error.URLError("down")) == "transport"
    assert failures.record(RuntimeError("notify unreachable")) == "transport"
    assert failures.record(KeyError("Summary")) == "data"
    assert failures.total == 3
    assert failures.summary() == "sends failed=3 (transport=2 data=1)"


def _envelope(ticket_id="acme/app#1"):
    return {"ticket": ticket_id, "summary": "secret payload must not print"}


def test_send_counted_success():
    failures = ticket_lib.SendFailures()
    data = ticket_lib.send_counted(_envelope, lambda env: {"sent": True}, failures, "acme/app#1", "still unsent")
    assert data == {"sent": True}
    assert failures.total == 0


@pytest.mark.parametrize("exc,kind", [
    (urllib.error.URLError("down"), "transport"),
    (RuntimeError("notify HTTP 500"), "transport"),
    (json.JSONDecodeError("bad", "doc", 0), "data"),
])
def test_send_counted_send_layer_failure(exc, kind, capsys):
    failures = ticket_lib.SendFailures()

    def boom(env):
        raise exc

    assert ticket_lib.send_counted(_envelope, boom, failures, "acme/app#1", "still unsent") is None
    assert failures.total == 1
    expected = "sends failed=1 (transport=1 data=0)" if kind == "transport" else "sends failed=1 (transport=0 data=1)"
    assert failures.summary() == expected
    err = capsys.readouterr().err
    assert "acme/app#1" in err and kind in err and type(exc).__name__ in err
    assert "secret payload" not in err  # envelope payload never printed


def test_send_counted_envelope_failure_is_data_and_send_not_called(capsys):
    failures = ticket_lib.SendFailures()
    called = []

    def bad_build():
        raise KeyError("Summary")

    def send_fn(env):
        called.append(env)
        return {"sent": True}

    assert ticket_lib.send_counted(bad_build, send_fn, failures, "acme/app#1", "reminder failed") is None
    assert called == []
    assert failures.summary() == "sends failed=1 (transport=0 data=1)"
    err = capsys.readouterr().err
    assert "acme/app#1" in err and "data" in err and "reminder failed" in err


MARKER = "PLANTED-PAYLOAD-MARKER-7f3a"


def test_send_counted_exception_message_never_printed(capsys):
    failures = ticket_lib.SendFailures()

    def boom(env):
        raise RuntimeError(f"notify failed for {MARKER}")

    assert ticket_lib.send_counted(_envelope, boom, failures, "acme/app#1", "left unsent") is None
    captured = capsys.readouterr()
    assert MARKER not in captured.out + captured.err
    assert "acme/app#1" in captured.err and "left unsent" in captured.err
    assert "transport" in captured.err and "RuntimeError" in captured.err
    assert failures.summary() == "sends failed=1 (transport=1 data=0)"


def test_send_counted_unlisted_envelope_exception_counted_not_raised(capsys):
    failures = ticket_lib.SendFailures()
    called = []

    def bad_build():
        raise http.client.HTTPException(f"envelope broke {MARKER}")

    def send_fn(env):
        called.append(env)
        return {"sent": True}

    assert ticket_lib.send_counted(bad_build, send_fn, failures, "acme/app#1", "still unsent") is None
    assert called == []
    captured = capsys.readouterr()
    assert MARKER not in captured.out + captured.err
    assert "transport" in captured.err and "HTTPException" in captured.err
    assert failures.summary() == "sends failed=1 (transport=1 data=0)"


# --- reminder pure helpers (no side effects on import) ---

def test_parse_opened():
    assert tickets_remind.parse_opened("2026-01-01 00:00") == datetime(2026, 1, 1, tzinfo=ticket_lib.LOCAL_TZ)
    assert tickets_remind.parse_opened("not-a-date") is None
    assert tickets_remind.parse_opened("") is None


def test_envelope_for_reminder_prefix_and_blank_dash():
    row = full_row("acme/app#1", "open", Summary="-", Branch="feat/x")
    plain = tickets_remind.envelope_for(row, reminder=False)
    assert plain["ticket"] == "acme/app#1"
    assert plain["repo"] == "acme/app"
    assert plain["summary"] == ""  # '-' blanked for envelopes
    reminded = tickets_remind.envelope_for(row, reminder=True)
    assert reminded["summary"].startswith("Reminder: ")


# --- exit-nonzero integration: remaining tickets still processed ---

def _setup_store(tmp_path, monkeypatch, rows):
    monkeypatch.setattr(ticket_lib, "TICKETS", tmp_path / "TICKETS.json")
    monkeypatch.setattr(ticket_lib, "LOCK", tmp_path / "TICKETS.json.lock")
    ticket_lib.write_rows(rows)


def test_remind_unsent_failure_counted_exit1_rest_processed(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [
        full_row("acme/app#bad", "unsent"),
        full_row("acme/app#good", "unsent"),
    ])

    def stub(env):
        if env["ticket"].endswith("#bad"):
            raise urllib.error.URLError("down")
        return {"sent": True, "message_id": "msg-1"}

    monkeypatch.setattr(tickets_remind, "send", stub)
    with pytest.raises(SystemExit) as excinfo:
        tickets_remind.main()
    assert excinfo.value.code == 1
    captured = capsys.readouterr()
    assert "sends failed=1 (transport=1 data=0)" in captured.out
    assert "acme/app#bad" in captured.err and "transport" in captured.err
    by_ticket = {r["Ticket"]: r for r in ticket_lib.read_rows()}
    assert by_ticket["acme/app#bad"]["Status"] == "unsent"
    assert by_ticket["acme/app#good"]["Status"] == "open"
    assert by_ticket["acme/app#good"]["Msg ID"] == "msg-1"


def test_remind_reminder_failure_counted_exit1(tmp_path, monkeypatch, capsys):
    opened = (ticket_lib.now() - timedelta(hours=25)).strftime("%Y-%m-%d %H:%M")
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#open24", "open", opened=opened)])

    def stub(env):
        raise RuntimeError("notify HTTP 500")

    monkeypatch.setattr(tickets_remind, "send", stub)
    with pytest.raises(SystemExit) as excinfo:
        tickets_remind.main()
    assert excinfo.value.code == 1
    captured = capsys.readouterr()
    assert "sends failed=1 (transport=1 data=0)" in captured.out
    assert "reminder failed" in captured.err
    row = ticket_lib.read_rows()[0]
    assert row["Reminded"] == "-"  # not stamped on failure


def test_remind_clean_run_summary_zero_and_no_exit(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#fresh", "open")])
    monkeypatch.setattr(tickets_remind, "send", lambda env: {"sent": True})
    tickets_remind.main()  # must not raise
    assert "sends failed=0 (transport=0 data=0)" in capsys.readouterr().out


def test_ticket_retry_failure_counted_exit1(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [
        full_row("acme/app#bad", "unsent"),
        full_row("acme/app#good", "unsent"),
    ])

    def stub(env):
        if env["ticket"].endswith("#bad"):
            raise RuntimeError("notify unreachable")
        return {"sent": True, "message_id": "msg-2"}

    monkeypatch.setattr(ticket, "send", stub)
    with pytest.raises(SystemExit) as excinfo:
        ticket.cmd_retry(types.SimpleNamespace())
    assert excinfo.value.code == 1
    captured = capsys.readouterr()
    assert "sends failed=1 (transport=1 data=0)" in captured.out
    assert "acme/app#bad" in captured.err and "still unsent" in captured.err
    by_ticket = {r["Ticket"]: r for r in ticket_lib.read_rows()}
    assert by_ticket["acme/app#bad"]["Status"] == "unsent"
    assert by_ticket["acme/app#good"]["Status"] == "open"


def test_remind_unlisted_exception_batch_continues_exit1_no_leak(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [
        full_row("acme/app#bad", "unsent"),
        full_row("acme/app#good", "unsent"),
    ])

    def stub(env):
        if env["ticket"].endswith("#bad"):
            raise http.client.HTTPException(f"send broke {MARKER}")
        return {"sent": True, "message_id": "msg-3"}

    monkeypatch.setattr(tickets_remind, "send", stub)
    with pytest.raises(SystemExit) as excinfo:
        tickets_remind.main()
    assert excinfo.value.code == 1
    captured = capsys.readouterr()
    assert MARKER not in captured.out + captured.err
    assert "sends failed=1 (transport=1 data=0)" in captured.out
    assert "acme/app#bad" in captured.err and "HTTPException" in captured.err
    by_ticket = {r["Ticket"]: r for r in ticket_lib.read_rows()}
    assert by_ticket["acme/app#bad"]["Status"] == "unsent"
    assert by_ticket["acme/app#good"]["Status"] == "open"


def test_remind_bad_opened_counts_data_exit1_no_send(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#badopened", "open", opened="not-a-date")])
    called = []

    def stub(env):
        called.append(env)
        return {"sent": True, "message_id": "msg-4"}

    monkeypatch.setattr(tickets_remind, "send", stub)
    with pytest.raises(SystemExit) as excinfo:
        tickets_remind.main()
    assert excinfo.value.code == 1
    assert called == []  # skip: no send attempted for malformed row
    captured = capsys.readouterr()
    assert "sends failed=1 (transport=0 data=1)" in captured.out
    assert "bad Opened; skip" in captured.out


# --- S2 lifecycle guards: reply/close transitions + atomic pr dedupe ---

def _ns(**kw):
    return types.SimpleNamespace(**kw)


def test_reply_on_closed_refuses(tmp_path, monkeypatch):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#1", "closed", Closed="2026-01-02 00:00")])
    with pytest.raises(SystemExit) as excinfo:
        ticket.cmd_reply(_ns(ticket="acme/app#1"))
    assert "acme/app#1" in str(excinfo.value) and "already closed" in str(excinfo.value)
    row = ticket_lib.read_rows()[0]
    assert row["Status"] == "closed" and row["Answered"] == "-"


def test_reply_on_unsent_refuses(tmp_path, monkeypatch):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#1", "unsent")])
    with pytest.raises(SystemExit) as excinfo:
        ticket.cmd_reply(_ns(ticket="acme/app#1"))
    assert "acme/app#1" in str(excinfo.value) and "not sent" in str(excinfo.value)
    assert ticket_lib.read_rows()[0]["Status"] == "unsent"


def test_reply_open_to_answered_stamps(tmp_path, monkeypatch):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#1", "open")])
    ticket.cmd_reply(_ns(ticket="acme/app#1"))
    row = ticket_lib.read_rows()[0]
    assert row["Status"] == "answered" and row["Answered"] != "-"
    ticket.cmd_reply(_ns(ticket="acme/app#1"))  # answered->answered re-stamp ok
    assert ticket_lib.read_rows()[0]["Status"] == "answered"


def test_close_twice_idempotent_stamp_preserved(tmp_path, monkeypatch):
    _setup_store(tmp_path, monkeypatch, [full_row("acme/app#1", "open")])
    ticket.cmd_close(_ns(ticket="acme/app#1"))
    first = ticket_lib.read_rows()[0]
    assert first["Status"] == "closed" and first["Closed"] != "-"
    ticket.cmd_close(_ns(ticket="acme/app#1"))  # idempotent, no re-stamp
    second = ticket_lib.read_rows()[0]
    assert second["Status"] == "closed"
    assert second["Closed"] == first["Closed"]


def test_cmd_pr_twice_same_url_single_send_single_row(tmp_path, monkeypatch, capsys):
    _setup_store(tmp_path, monkeypatch, [])
    calls = []

    def stub(env):
        calls.append(env)
        return {"sent": True, "message_id": "msg-pr1"}

    monkeypatch.setattr(ticket, "send", stub)
    args = _ns(repo="svc-a", number="7", title="Fix thing",
               url="https://github.com/org/svc-a/pull/7", branch="opencode/t1",
               context="ctx")
    ticket.cmd_pr(args)
    first_tid = capsys.readouterr().out.splitlines()[0]
    ticket.cmd_pr(args)
    second_out = capsys.readouterr().out.splitlines()
    assert second_out == [first_tid]
    assert len(calls) == 1
    rows = ticket_lib.read_rows()
    assert len(rows) == 1
    assert rows[0]["Ticket"] == first_tid
    assert rows[0]["Status"] == "open"
    assert "base branch" in rows[0]["Action"]
    assert "merge to dev" not in rows[0]["Action"]


def test_cmd_pr_empty_url_refuses_no_row_no_send(tmp_path, monkeypatch):
    _setup_store(tmp_path, monkeypatch, [])
    called = []
    monkeypatch.setattr(ticket, "send", lambda env: called.append(env) or {"sent": True})
    args = _ns(repo="svc-a", number="7", title="Fix thing", url="",
               branch="opencode/t1", context="ctx")
    with pytest.raises(SystemExit) as excinfo:
        ticket.cmd_pr(args)
    assert "url" in str(excinfo.value)
    assert ticket_lib.read_rows() == []
    assert called == []


def test_source_grep_clean_no_athens_no_dead_fail():
    src = Path(__file__).resolve().parents[1]
    lib_text = (src / "ticket_lib.py").read_text()
    assert "ATHENS" not in lib_text
    assert "def fail(" not in lib_text
    for name in ("autoclose-info-tickets.py", "tickets_remind.py", "ticket.py"):
        text = (src / name).read_text()
        assert "ATHENS" not in text, name
    assert "Europe/Athens" not in (src / "autoclose-info-tickets.py").read_text()
