"""Black-box parity suite for scripts/sabo.py (v1 step 9a).

Drives the real CLI against throwaway repos + local bare remotes. The
opencode/gh/gitleaks binaries are stubs pointed to by sabo.toml keys only
(opencode_bin / gh_bin / gitleaks_bin - no env seams, F23). The opencode
stub consumes a scripted plan (stub-plan.json beside the stub): each step
may write files, commit, choose rc/stderr, or (review steps) emit a
SABO_RESULT verdict. Every invocation is logged to invocations.jsonl.
"""

import errno
import importlib.util
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SABO = ROOT / "scripts" / "sabo.py"

OPENCODE_STUB = r'''
import json, os, subprocess, sys, time
from pathlib import Path
here = Path(__file__).resolve().parent
started = time.time()
argv = sys.argv[1:]
session = model = agent = None
for i, a in enumerate(argv):
    if a in ("--session-id", "--session") and i + 1 < len(argv):
        session = argv[i + 1]
    if a == "-m" and i + 1 < len(argv):
        model = argv[i + 1]
    if a == "--agent" and i + 1 < len(argv):
        agent = argv[i + 1]
prompt = argv[-1] if argv else ""
with open(here / "started.jsonl", "a") as fh:
    fh.write(json.dumps({"pid": os.getpid(), "started": started}) + "\n")
# Allowlist mirroring real `opencode run --help` (v2.7.0): unknown flags
# (incl. --session-id) are rejected like the real CLI.
VALUE_FLAGS = {"--session", "-s", "--model", "-m", "--agent", "--format",
               "--file", "-f", "--title", "--log-level", "--server",
               "--worktree", "-w", "--completions"}
BOOL_FLAGS = {"--standalone", "--auto", "--continue", "-c", "--fork",
              "--archived", "--thinking", "--help", "-h", "--version", "-v",
              "--print-logs", "--wizard"}
def valid_argv(a):
    if not a or a[0] != "run":
        return False
    toks = a[1:-1] if len(a) > 1 else []
    i = 0
    while i < len(toks):
        tok = toks[i]
        if tok in VALUE_FLAGS:
            i += 2
        elif tok in BOOL_FLAGS:
            i += 1
        elif tok.startswith("-"):
            return False
        else:
            i += 1
    return True
rc = 0
kind = "review" if agent == "plan" else "build"
step = {}
if not valid_argv(argv):
    print(f"error: unknown flag or bad subcommand: {argv}", file=sys.stderr)
    rc = 2
else:
    plan_file = here / "stub-plan.json"
    plan = json.loads(plan_file.read_text()) if plan_file.exists() else []
    idx = next((i for i, s in enumerate(plan) if s.get("expect", kind) == kind), None)
    if idx is not None:
        step = plan.pop(idx)
    plan_file.write_text(json.dumps(plan))
    if kind == "review":
        def _g(*a):
            r = subprocess.run(["git", *a], capture_output=True, text=True)
            return r.stdout.strip() if r.returncode == 0 else ""
        _branch = _g("rev-parse", "--abbrev-ref", "HEAD")
        _head = _g("rev-parse", "HEAD")
        _ct = _g("log", "-1", "--format=%ct", "HEAD")
        _remote = ""
        _lsr = subprocess.run(["git", "ls-remote", "origin", f"refs/heads/{_branch}"],
                              capture_output=True, text=True) if _branch else None
        if _lsr is not None and _lsr.returncode == 0 and _lsr.stdout.strip():
            _remote = _lsr.stdout.split()[0]
        with open(here / "review-head.jsonl", "a") as fh:
            fh.write(json.dumps({"started": started, "branch": _branch, "head": _head,
                                   "remote_head": _remote,
                                   "commit_time": int(_ct) if _ct.isdigit() else None}) + "\n")
    sleeper_pid = None
    if step.get("sleeper"):
        sp = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        sleeper_pid = sp.pid
        (here / "sleeper.pid").write_text(str(sleeper_pid))
    for rel, content in step.get("files", {}).items():
        p = Path(rel)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)
    for rel, content in step.get("append_files", {}).items():
        p = Path(rel)
        p.parent.mkdir(parents=True, exist_ok=True)
        with p.open("a") as fh:
            fh.write(content)
    if step.get("commits"):
        subprocess.run(["git", "add", "-A"], check=True)
        subprocess.run(["git", "-c", "user.name=stub", "-c", "user.email=stub@localhost",
                        "commit", "-q", "-m", "stub commit"], check=True)
    if step.get("sleep"):
        time.sleep(float(step["sleep"]))
    if kind == "review":
        if "raw_stdout" in step:
            sys.stdout.write(step["raw_stdout"] + "\n")
        else:
            print(step.get("stdout", "Must: nothing\n").rstrip("\n"))
            print(f"SABO_RESULT status={step.get('verdict', 'approved')}")
    else:
        print(step.get("stdout", "stub build done"))
    if step.get("stderr"):
        print(step["stderr"], file=sys.stderr)
    rc = int(step.get("rc", 0))
with open(here / "invocations.jsonl", "a") as fh:
    fh.write(json.dumps({"argv": argv, "session": session, "model": model,
                         "agent": agent, "cwd": os.getcwd(), "prompt": prompt[:4000],
                         "pid": os.getpid(), "started": started, "ended": time.time(),
                         "gh_token": os.environ.get("GH_TOKEN"),
                         "xdg_data": os.environ.get("XDG_DATA_HOME"), "xdg_state": os.environ.get("XDG_STATE_HOME"),
                         "xdg_cache": os.environ.get("XDG_CACHE_HOME"), "xdg_config": os.environ.get("XDG_CONFIG_HOME"),
                         "disable_autoupdate": os.environ.get("OPENCODE_DISABLE_AUTOUPDATE"),
                         "opencode_config": os.environ.get("OPENCODE_CONFIG_CONTENT")}) + "\n")
sys.exit(rc)
'''

GH_STUB = r'''
import json, os, sys, time
from pathlib import Path
here = Path(__file__).resolve().parent
with open(here / "invocations-gh.jsonl", "a") as fh:
    fh.write(json.dumps({"argv": sys.argv[1:], "gh_token": os.environ.get("GH_TOKEN")}) + "\n")
plan = {}
pf = here / "gh-plan.json"
if pf.exists():
    plan = json.loads(pf.read_text())
if plan.get("hang") and sys.argv[1:3] == ["pr", "create"]:
    time.sleep(float(plan["hang"]))
if plan.get("hang_list") and sys.argv[1:3] == ["pr", "list"]:
    time.sleep(float(plan["hang_list"]))
if sys.argv[1:3] == ["pr", "list"]:
    if plan.get("list_rc"):
        print("gh: list failed", file=sys.stderr)
        sys.exit(int(plan["list_rc"]))
    if plan.get("list_url"):
        print(plan["list_url"])
    sys.exit(0)
if plan.get("rc"):
    print("gh: create failed", file=sys.stderr)
    sys.exit(int(plan["rc"]))
print("https://example.invalid/pull/42")
'''

FAKE_GIT = r'''
import json, os, sys, time
from pathlib import Path
here = Path(__file__).resolve().parent
args = sys.argv[1:]
sub = args[2] if args[:1] == ["-C"] and len(args) > 2 else (args[0] if args else "")
if sub == "remote" and len(args) > 3 and args[3] == "set-head":
    sub = "set-head"
mode = {}
mf = here / "git-fake-mode.json"
if mf.exists():
    mode = json.loads(mf.read_text())
if sub in ("fetch", "ls-remote", "push", "set-head", "clone"):
    cf = here / "git-fake-counts.json"
    counts = json.loads(cf.read_text()) if cf.exists() else {}
    counts[sub] = counts.get(sub, 0) + 1
    cf.write_text(json.dumps(counts))
    if mode.get("hang") == sub:
        if sub == "clone" and len(args) > 2:
            Path(args[2]).mkdir(parents=True, exist_ok=True)
            (Path(args[2]) / "partial").write_text("partial")
        time.sleep(30)
    if sub == "fetch" and counts[sub] <= int(mode.get("fetch_fail_times", 0)):
        print("fake fetch failed", file=sys.stderr)
        sys.exit(1)
os.execv(REAL_GIT, [REAL_GIT] + args)
'''


def install_fake_git(fx, monkeypatch, mode):
    """Put a `git` shim first on PATH: delegates to real git except the
    scripted fetch/ls-remote/push misbehavior in git-fake-mode.json."""
    shim = fx.tmp / "fakegit"
    shim.mkdir(exist_ok=True)
    write_exe(shim / "git", FAKE_GIT.replace("REAL_GIT", repr(shutil.which("git"))))
    (shim / "git-fake-mode.json").write_text(json.dumps(mode))
    monkeypatch.setenv("PATH", f"{shim}{os.pathsep}{os.environ['PATH']}")
    return shim


def fake_git_counts(fx):
    f = fx.tmp / "fakegit" / "git-fake-counts.json"
    return json.loads(f.read_text()) if f.exists() else {}


def error_text(fx, tid):
    conn = fx.db()
    rows = conn.execute("SELECT evidence_json FROM runs WHERE task_id = ? ORDER BY id", (tid,)).fetchall()
    conn.close()
    return "\n".join(json.loads(r[0]).get("error", "") for r in rows)


def git(cwd, *args):
    res = subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True)
    assert res.returncode == 0, f"git {' '.join(args)}: {res.stderr}"
    return res.stdout.strip()


def write_exe(path, body):
    path.write_text("#!/usr/bin/env python3\n" + body)
    path.chmod(0o755)


class Fx:
    def __init__(self, tmp_path, gitleaks_rc=0, build_fallback="", run_timeout=60, notify_url="", net_timeout=120, review_timeout=900, state_max_bytes=None):
        self.tmp = tmp_path
        self.ws = tmp_path / "ws"
        self.ws.mkdir()
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        write_exe(self.bin / "opencode-stub", OPENCODE_STUB)
        (self.bin / "stub-plan.json").write_text("[]")
        write_exe(self.bin / "gh-stub", GH_STUB)
        (self.bin / "gh-plan.json").write_text("{}")
        write_exe(self.bin / "gitleaks-stub", f"import sys\nsys.exit({gitleaks_rc})\n")
        self.run_timeout = run_timeout
        self.net_timeout = net_timeout
        self.review_timeout = review_timeout
        self.notify_url = notify_url
        self.state_max_bytes = state_max_bytes
        self.write_config(build_fallback)

    def write_config(self, build_fallback=""):
        def s(v):
            return json.dumps(str(v))
        (self.ws / "sabo.toml").write_text(
            f'state_db = ".sabo/state.db"\n\n[lanes]\nbuild = "main/model"\n'
            f'review = "review/model"\nplan = ""\nbuild_fallback = {s(build_fallback)}\n'
            f'opencode_bin = {s(self.bin / "opencode-stub")}\n'
            f'gh_bin = {s(self.bin / "gh-stub")}\n'
            f'gitleaks_bin = {s(self.bin / "gitleaks-stub")}\n\n[worker]\n'
            f'poll_seconds = 1\nrun_timeout_seconds = {int(self.run_timeout)}\nverify_timeout_seconds = 60\n'
            f'net_timeout_seconds = {int(self.net_timeout)}\nreview_timeout_seconds = {int(self.review_timeout)}\n'
            + (f'state_max_bytes = {int(self.state_max_bytes)}\n' if self.state_max_bytes is not None else '')
            + f'notify_url = {s(self.notify_url)}\n')

    def make_repo(self, origin=True, name="app"):
        work = self.tmp / name
        work.mkdir()
        git(work, "init", "-q", "-b", "main")
        git(work, "config", "user.email", "t@localhost")
        git(work, "config", "user.name", "t")
        (work / "README.md").write_text("seed\n")
        (work / "verify.py").write_text(
            "import pathlib, sys\n"
            "p = pathlib.Path('hello.txt')\n"
            "sys.exit(0 if p.exists() and p.read_text().strip() == 'good' else 1)\n")
        git(work, "add", "-A")
        git(work, "commit", "-q", "-m", "seed")
        bare = None
        if origin:
            bare = self.tmp / f"{name}.git"
            subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
            git(work, "remote", "add", "origin", str(bare))
            git(work, "push", "-q", "origin", "main")
        return work, bare

    def sabo(self, *args, expect=0, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        res = subprocess.run([sys.executable, str(SABO), *args], cwd=str(self.ws),
                             capture_output=True, text=True, timeout=180, env=env)
        if expect is not None:
            assert res.returncode == expect, f"sabo {args}: rc={res.returncode}\n{res.stdout}\n{res.stderr}"
        return res

    def add_repo(self, work, verify="python3 verify.py"):
        args = ["add", str(work)]
        if verify is not None:
            args += ["--verify", verify]
        self.sabo(*args)

    def enqueue(self, task="do the thing", no_review=False, repo="app"):
        args = ["run", repo, task]
        if no_review:
            args.append("--no-review")
        res = self.sabo(*args)
        return res.stdout.split()[0]

    def plan(self, steps):
        (self.bin / "stub-plan.json").write_text(json.dumps(steps))

    def gh_plan(self, plan):
        (self.bin / "gh-plan.json").write_text(json.dumps(plan))

    def worker(self):
        return self.sabo("worker", "--once")

    def status(self, tid):
        res = self.sabo("status")
        for line in res.stdout.splitlines():
            if line.split()[0] == str(tid):
                return line
        raise AssertionError(f"task {tid} missing from status:\n{res.stdout}")

    def db(self):
        conn = sqlite3.connect(str(self.ws / ".sabo" / "state.db"))
        conn.row_factory = sqlite3.Row
        return conn

    def task_row(self, tid):
        conn = self.db()
        row = conn.execute("SELECT * FROM tasks WHERE id = ?", (tid,)).fetchone()
        conn.close()
        return row

    def invocations(self):
        f = self.bin / "invocations.jsonl"
        return [json.loads(l) for l in f.read_text().splitlines()] if f.exists() else []

    def gh_invocations(self):
        f = self.bin / "invocations-gh.jsonl"
        return [json.loads(l) for l in f.read_text().splitlines()] if f.exists() else []

    def finalize_evidence(self, tid):
        conn = self.db()
        rows = conn.execute("SELECT evidence_json FROM runs WHERE task_id = ? AND lane = 'finalize' ORDER BY id",
                            (tid,)).fetchall()
        conn.close()
        return json.loads(rows[-1]["evidence_json"]) if rows else {}

    def started(self):
        f = self.bin / "started.jsonl"
        return [json.loads(l) for l in f.read_text().splitlines()] if f.exists() else []

    def review_heads(self):
        f = self.bin / "review-head.jsonl"
        return [json.loads(l) for l in f.read_text().splitlines()] if f.exists() else []


def load_sabo_module():
    spec = importlib.util.spec_from_file_location("sabo_runner", SABO)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture
def fx(tmp_path):
    return Fx(tmp_path)


def build_invocations(fx):
    return [i for i in fx.invocations() if i["agent"] != "plan"]


def review_invocations(fx):
    return [i for i in fx.invocations() if i["agent"] == "plan"]


def test_happy_path_done(fx):
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("add hello")
    fx.worker()
    line = fx.status(tid)
    assert " done " in f" {line} " or " done verify=" in line
    assert "verify=pass" in line and "review=approved" in line
    assert "pr=https://example.invalid/pull/42" in line
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["pr_url"].endswith("/pull/42")
    # remote SHA == local/pushed SHA, content landed on origin branch
    origin_sha = git(bare, "rev-parse", f"refs/heads/opencode/{tid}")
    assert origin_sha == row["pushed_sha"]
    assert git(bare, "show", f"opencode/{tid}:hello.txt") == "good"
    log = fx.sabo("log", tid).stdout
    assert "stub build done" in log and "SABO_RESULT" in log
    # MUST 1: real v2 spawn flags (--session/--auto, never --session-id)
    for inv in fx.invocations():
        assert "--auto" in inv["argv"] and "--session" in inv["argv"]
        assert "--session-id" not in inv["argv"]
    # MUST 2 success path: back on base branch, clean tree
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""


def test_commit_push_before_first_review(fx):
    """Agent edits files without committing; the edit must be committed
    AND pushed before the first review run starts (stub records local +
    remote HEAD at review start), the review must bind to that pushed
    sha, and the final pushed sha must contain the edit."""
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good", "README.md": "edited\n"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("edit tracked file")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["pushed_sha"]
    heads = fx.review_heads()
    assert len(heads) == 1
    first = heads[0]
    # at first review start, local HEAD already contained the (tracked) edit
    assert first["head"] and git(work, "show", f'{first["head"]}:README.md') == "edited"
    # ...and origin already had that exact sha: pushed before review
    assert first["remote_head"] == first["head"]
    # commit timestamp <= review start, in both stub log and runs table
    assert first["commit_time"] is not None and first["commit_time"] <= first["started"]
    conn = fx.db()
    review_run = conn.execute(
        "SELECT started_at, evidence_json FROM runs WHERE task_id = ? AND lane = 'review' ORDER BY id LIMIT 1",
        (tid,)).fetchone()
    conn.close()
    assert review_run is not None
    assert json.loads(review_run["evidence_json"])["bound_head"] == row["pushed_sha"] == first["head"]
    run_start = datetime.strptime(review_run["started_at"], "%Y-%m-%dT%H:%M:%SZ").replace(
        tzinfo=timezone.utc).timestamp()
    assert first["commit_time"] <= run_start
    # final pushed sha (on origin) contains the edits
    assert git(bare, "show", f"opencode/{tid}:README.md") == "edited"
    assert git(bare, "show", f"opencode/{tid}:hello.txt") == "good"
    assert git(bare, "rev-parse", f"refs/heads/opencode/{tid}") == row["pushed_sha"]


def test_verify_fail_repair_pass_same_session(fx):
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "bad"}},
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("fix hello")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    builds = build_invocations(fx)
    assert len(builds) == 2
    assert builds[0]["session"] and builds[0]["session"] == builds[1]["session"]
    assert "repair turn" in builds[1]["prompt"]


def test_verify_absent_unverified_not_done(fx):
    """R3/D1 (C9): no verify cmd still delivers — committed, pushed,
    reviewed, PR'd; terminal unverified verify=none, never done, no stash."""
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work, verify=None)  # no package.json/Makefile -> detect empty
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("no verify repo")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "unverified" and row["state"] != "done"
    assert row["verify"] == "none" and "verify=none" in fx.status(tid)
    assert row["pushed_sha"] and row["pushed_sha"] != git(bare, "rev-parse", "main")
    assert row["pushed_sha"] == git(bare, "rev-parse", f"refs/heads/opencode/{tid}")
    assert row["pr_url"] == "https://example.invalid/pull/42"
    assert git(bare, "show", f"opencode/{tid}:hello.txt") == "good"
    gh_bodies = [" ".join(inv["argv"]) for inv in fx.gh_invocations()]
    assert gh_bodies and all("verify=none" in b for b in gh_bodies)
    assert all("verify=pass" not in b for b in gh_bodies)
    ev = fx.finalize_evidence(tid)
    assert not ev.get("stash_ref") and ev.get("clean") is True and ev.get("branch_after") == "main"
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    assert f"sabo-runner-{tid}" not in git(work, "stash", "list")
    # ...so the NEXT task in the same repo runs unblocked
    fx.add_repo(work)  # now register a verify cmd for the follow-up task
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid2 = fx.enqueue("second task after unverified")
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"


def test_review_rejected_repair_approve(fx):
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "rejected", "stdout": "Must: add fix.txt\nShould: polish\n"},
        {"expect": "build", "files": {"fix.txt": "fixed"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("hello plus fix")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["review"] == "approved"
    assert len(review_invocations(fx)) == 2
    builds = build_invocations(fx)
    assert len(builds) == 2 and builds[0]["session"] == builds[1]["session"]
    assert "Must: add fix.txt" in builds[1]["prompt"]
    assert git(bare, "show", f"opencode/{tid}:fix.txt") == "fixed"


def test_provider_fail_fallback_once(fx):
    fx.write_config(build_fallback="fallback/model")
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "rc": 1, "stderr": "provider error: connection reset by peer",
         "files": {"partial.txt": "partial work"}},
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("fallback please")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done"
    builds = build_invocations(fx)
    assert [b["model"] for b in builds] == ["main/model", "fallback/model"]
    # partial work preserved through the stash round-trip
    assert git(bare, "show", f"opencode/{tid}:partial.txt") == "partial work"
    conn = fx.db()
    fb = conn.execute("SELECT * FROM runs WHERE task_id = ? AND lane = 'build-fallback'", (tid,)).fetchall()
    conn.close()
    assert len(fb) == 1


def test_local_only_repo(fx):
    work, _bare = fx.make_repo(origin=False)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("local only")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done"
    assert row["pushed_sha"] == git(work, "rev-parse", f"opencode/{tid}")
    assert row["pr_url"] == "" and "pr=-" in fx.status(tid)
    assert fx.gh_invocations() == []
    conn = fx.db()
    evs = [r["evidence_json"] for r in conn.execute(
        "SELECT evidence_json FROM runs WHERE task_id = ?", (tid,)).fetchall()]
    conn.close()
    assert any('"local_only": 1' in e for e in evs)


def test_local_only_no_verify_ends_unverified(fx):
    """R3/D1: local-only + verify=none -> local commit kept, pushed_sha is
    the local head, pr empty, terminal unverified (not done)."""
    work, _bare = fx.make_repo(origin=False)
    fx.add_repo(work, verify="")
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("local only no verify")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "unverified" and row["state"] != "done"
    assert row["verify"] == "none" and "verify=none" in fx.status(tid)
    assert row["pushed_sha"] == git(work, "rev-parse", f"opencode/{tid}")
    assert row["pr_url"] == "" and "pr=-" in fx.status(tid)
    assert fx.gh_invocations() == []
    assert git(work, "show", f"opencode/{tid}:hello.txt") == "good"
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""


def test_verify_none_review_repair_passes_through(fx):
    """R3/D1 guard: a review-repair round treats verify=none as
    pass-through, not failure; delivery ends unverified with PR."""
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work, verify="")
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "rejected", "stdout": "Must: add fix.txt\n"},
        {"expect": "build", "files": {"fix.txt": "fixed"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("repair without verify")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "unverified" and row["verify"] == "none" and row["review"] == "approved"
    assert row["pr_url"] == "https://example.invalid/pull/42"
    assert git(bare, "show", f"opencode/{tid}:fix.txt") == "fixed"
    gh_bodies = [" ".join(inv["argv"]) for inv in fx.gh_invocations()]
    assert gh_bodies and all("verify=none" in b for b in gh_bodies)


def test_reclone_resume_origin_branch(fx):
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("first pass")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    # simulate re-clone: local ticket branch gone, origin branch exists
    git(work, "checkout", "-q", "main")
    git(work, "branch", "-D", f"opencode/{tid}")
    fx.plan([
        {"expect": "build", "files": {"second.txt": "two"}},
        {"expect": "review", "verdict": "approved"},
    ])
    fx.sabo("retry", tid, "add second file")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done"
    assert git(bare, "show", f"opencode/{tid}:hello.txt") == "good"
    assert git(bare, "show", f"opencode/{tid}:second.txt") == "two"
    builds = build_invocations(fx)
    assert len(builds) == 2 and builds[0]["session"] == builds[1]["session"]


def test_cas_kill_resume(fx):
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    done_tid = fx.enqueue("completed work", no_review=True)
    fx.worker()
    assert fx.task_row(done_tid)["state"] == "done"
    stuck_tid = fx.enqueue("killed mid-run", no_review=True)
    conn = fx.db()
    dead_pid = 999999
    with pytest.raises(ProcessLookupError):
        os.kill(dead_pid, 0)
    conn.execute("UPDATE tasks SET state = 'running', pid = ? WHERE id = ?", (dead_pid, stuck_tid))
    conn.commit()
    conn.close()
    before = len(fx.invocations())
    fx.worker()  # startup recovery marks interrupted; nothing re-dispatched
    assert fx.task_row(stuck_tid)["state"] == "interrupted"
    assert fx.task_row(done_tid)["state"] == "done"
    assert len(fx.invocations()) == before


def test_gitleaks_fail_closed(tmp_path):
    fx = Fx(tmp_path, gitleaks_rc=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("blocked by scanner", no_review=True)
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["pushed_sha"] == ""
    assert git(work, "rev-parse", f"opencode/{tid}") == git(work, "rev-parse", "main")
    assert "gitleaks" in fx.sabo("log", tid).stdout


def test_detect_verify_from_package_json(fx):
    work, _bare = fx.make_repo(origin=True)
    (work / "package.json").write_text(json.dumps({"scripts": {"test": "node test.js"}}))
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "pkg")
    fx.sabo("add", str(work))  # no --verify: detect from package.json
    toml = (fx.ws / "sabo.toml").read_text()
    assert "npm test" in toml


def test_verdict_last_line_only(fx):
    """SHOULD 3: approved marker + trailing line -> unverified malformed."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "raw_stdout": "findings\nSABO_RESULT status=approved\ntrailing line"},
    ])
    tid = fx.enqueue("trailing verdict")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "unverified"


def test_merge_base_diff_excludes_advanced_base(fx):
    """SHOULD 4: base advanced after branching; review diff starts at the
    merge-base, so base-side changes never enter the injected diff."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("first pass")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    git(work, "checkout", "-q", "main")
    (work / "base.txt").write_text("base-marker-content\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "advance base")
    git(work, "push", "-q", "origin", "main")
    fx.plan([
        {"expect": "build", "files": {"second.txt": "two"}},
        {"expect": "review", "verdict": "approved"},
    ])
    fx.sabo("retry", tid, "add second")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    reviews = review_invocations(fx)
    assert len(reviews) == 2
    assert "hello.txt" in reviews[-1]["prompt"] and "second.txt" in reviews[-1]["prompt"]
    assert "base-marker-content" not in reviews[-1]["prompt"]
    assert "base.txt" not in reviews[-1]["prompt"]


def test_verify_repair_limit_exhausted(fx):
    """3 spawns (initial + 2 repairs), then failed; checkout clean on base."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "bad"}}] * 3)
    tid = fx.enqueue("never passes verify")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["verify"] == "fail"
    assert len(build_invocations(fx)) == 3
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    assert fx.finalize_evidence(tid).get("stash_ref")


def test_review_rounds_exhausted(fx):
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "rejected", "stdout": "Must: one\n"},
        {"expect": "build", "files": {"fix1.txt": "1"}},
        {"expect": "review", "verdict": "rejected", "stdout": "Must: two\n"},
        {"expect": "build", "files": {"fix2.txt": "2"}},
        {"expect": "review", "verdict": "rejected", "stdout": "Must: three\n"},
    ])
    tid = fx.enqueue("always rejected")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "rejected"
    assert len(review_invocations(fx)) == 3 and len(build_invocations(fx)) == 3


def test_pr_failure_pushed_no_pr(fx):
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.gh_plan({"rc": 1})
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("pr will fail")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "pushed_no_pr" and row["state"] != "done"
    assert row["pr_url"] == ""
    assert row["pushed_sha"] == git(bare, "rev-parse", f"refs/heads/opencode/{tid}")
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""


def test_head_moved_review_unverified(fx):
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved", "files": {"sneaky.txt": "x"}, "commits": True},
    ])
    tid = fx.enqueue("review moves head")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "unverified"


def test_prespawn_divergence_stop(fx):
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    git(work, "checkout", "-q", "-b", "tmp-div", "main")
    (work / "div-origin.txt").write_text("origin\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "origin side")
    git(work, "push", "-q", "origin", "tmp-div:opencode/1")
    git(work, "checkout", "-q", "main")
    git(work, "branch", "-D", "tmp-div")
    git(work, "checkout", "-q", "-b", "opencode/1", "main")
    (work / "div-local.txt").write_text("local\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "local side")
    git(work, "checkout", "-q", "main")
    tid = fx.enqueue("diverged branch")
    assert tid == "1"
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed"
    assert fx.invocations() == []  # stopped pre-spawn: never dispatched
    assert "diverged" in fx.sabo("log", tid).stdout


def test_lane_env_hardening(fx):
    """SHOULD 6: build strips inherited OPENCODE_CONFIG_CONTENT; review
    gets the bash deny cfg (web tools denied, S7)."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("env lanes")
    fx.sabo("worker", "--once", env_extra={"OPENCODE_CONFIG_CONTENT": "preset-inherited"})
    assert fx.task_row(tid)["state"] == "done"
    builds, reviews = build_invocations(fx), review_invocations(fx)
    assert builds and all(b["opencode_config"] is None for b in builds)
    assert reviews and all(r["opencode_config"] for r in reviews)
    cfg = reviews[0]["opencode_config"]
    assert '"webfetch":"deny"' in cfg and '"websearch":"deny"' in cfg
    assert '"shell":"deny"' in cfg and '"*.env.example":"allow"' in cfg
    assert '"*.env.sample":"allow"' in cfg and '"*.env.template":"allow"' in cfg


def test_symlink_lock_identity(fx):
    """SHOULD 7/F16: same repo via symlinked path -> one lock; a held lock
    makes the second task wait queued (no spawn), then it runs."""
    import fcntl
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    link = fx.tmp / "applink"
    link.symlink_to(work, target_is_directory=True)
    fx.sabo("add", str(link), "--verify", "python3 verify.py")
    mod = load_sabo_module()
    state_dir = fx.ws / ".sabo"
    assert mod.repo_lock_path(state_dir, work) == mod.repo_lock_path(state_dir, link)
    lock_path = mod.repo_lock_path(state_dir, link)
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    fd = open(lock_path, "a+")
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    try:
        tid = fx.enqueue("via symlink", no_review=True, repo="applink")
        fx.worker()
        assert fx.task_row(tid)["state"] == "queued"
        assert fx.invocations() == []
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        fd.close()
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"


def test_parallel_repos_concurrent(fx):
    """No concurrency cap: two repos' builds overlap in time."""
    w1, _b1 = fx.make_repo(origin=True, name="app")
    w2, _b2 = fx.make_repo(origin=True, name="app2")
    fx.add_repo(w1)
    fx.add_repo(w2)
    fx.plan([
        {"expect": "build", "sleep": 2, "files": {"hello.txt": "good"}},
        {"expect": "build", "sleep": 2, "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
        {"expect": "review", "verdict": "approved"},
    ])
    t1 = fx.enqueue("repo one")
    t2 = fx.enqueue("repo two", repo="app2")
    fx.worker()
    assert fx.task_row(t1)["state"] == "done" and fx.task_row(t2)["state"] == "done"
    builds = build_invocations(fx)
    assert len(builds) == 2
    assert max(b["started"] for b in builds) < min(b["ended"] for b in builds)


def test_spawn_timeout_kills_orphans(tmp_path):
    """Timeout kills the child group + tagged sleeper leftovers."""
    fx = Fx(tmp_path, run_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 30, "sleeper": True, "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("times out", no_review=True)
    t0 = time.monotonic()
    fx.worker()
    assert time.monotonic() - t0 < 20
    assert fx.task_row(tid)["state"] == "failed"
    sleeper_pid = int((fx.bin / "sleeper.pid").read_text())
    deadline = time.time() + 5
    while time.time() < deadline:
        try:
            os.kill(sleeper_pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError(f"sleeper {sleeper_pid} survived the timeout kill")


def test_notify_url_called_on_done(tmp_path):
    received = []

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            received.append(json.loads(body))
            self.send_response(200)
            self.end_headers()

        def log_message(self, *args):
            pass

    srv = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    try:
        fx = Fx(tmp_path, notify_url=f"http://127.0.0.1:{srv.server_address[1]}/hook")
        work, _bare = fx.make_repo(origin=True)
        fx.add_repo(work)
        fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
        tid = fx.enqueue("notify me", no_review=True)
        fx.worker()
        assert fx.task_row(tid)["state"] == "done"
    finally:
        srv.shutdown()
    assert received and received[0]["state"] == "done" and str(received[0]["task"]) == tid


def test_gc_reaps_old_session_dirs(fx):
    root = fx.ws / ".sabo" / "sessions"
    old = root / "old-session"
    fresh = root / "fresh-session"
    old.mkdir(parents=True)
    fresh.mkdir(parents=True)
    (old / "f.txt").write_text("x")
    (fresh / "f.txt").write_text("x")
    old_t = time.time() - 8 * 86400
    os.utime(old / "f.txt", (old_t, old_t))
    os.utime(old, (old_t, old_t))
    fx.worker()  # startup GC
    assert not old.exists() and fresh.exists()


def test_sigterm_stops_worker(fx):
    """SHOULD 8: SIGTERM stops launches, kills the active child, bounded
    exit; the killed mid-run task is recovered as interrupted next start."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 30, "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("sigterm victim", no_review=True)
    proc = subprocess.Popen([sys.executable, str(SABO), "worker"], cwd=str(fx.ws),
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        deadline = time.time() + 10
        while time.time() < deadline and not fx.started():
            time.sleep(0.1)
        assert fx.started(), "stub build never started"
        child_pid = fx.started()[0]["pid"]
        proc.send_signal(15)
        rc = proc.wait(timeout=20)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=10)
    assert rc == 130
    deadline = time.time() + 5
    while time.time() < deadline:
        try:
            os.kill(child_pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError("stub child survived SIGTERM shutdown")
    fx.worker()
    assert fx.task_row(tid)["state"] == "interrupted"


def test_scanner_env_example_allowed_junk_patched(fx):
    """SHOULD 5: .env.example carve-out passes; node_modules junk path is
    refused at commit and cleanup saves a patch + resets clean."""
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "no_review": True,
              "files": {".env.example": "EXAMPLE=placeholder\n", "hello.txt": "good"}}])
    t1 = fx.enqueue("env example ok", no_review=True)
    fx.worker()
    assert fx.task_row(t1)["state"] == "done"
    assert git(bare, "show", f"opencode/{t1}:.env.example") == "EXAMPLE=placeholder"
    fx.plan([{"expect": "build", "files": {"node_modules/pkg/index.js": "x", "hello.txt": "good"}}])
    t2 = fx.enqueue("junk path", no_review=True)
    fx.worker()
    row = fx.task_row(t2)
    assert row["state"] == "failed"
    ev = fx.finalize_evidence(t2)
    assert ev.get("patch") and Path(ev["patch"]).exists()
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""


def test_scanner_secret_path_quarantine(fx):
    """R3/D2 (C10): a .env secret path is refused at commit; finalize moves
    it FIRST to runs/<id>/quarantine/ (dir 0700, file 0600), scans+stashes
    the remaining work, restores base clean; next task runs unblocked."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {".env": "k=v\n", "sub/.env": "k2=v2\n", "hello.txt": "good"}}])
    tid = fx.enqueue("secret path", no_review=True)
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed"
    qdir = fx.ws / ".sabo" / "runs" / str(tid) / "quarantine"
    qfile = qdir / ".env"
    assert qfile.read_text() == "k=v\n"
    assert (qdir / "sub" / ".env").read_text() == "k2=v2\n"
    assert qdir.stat().st_mode & 0o777 == 0o700
    assert qfile.stat().st_mode & 0o777 == 0o600
    assert not (work / ".env").exists()
    ev = fx.finalize_evidence(tid)
    assert ev.get("quarantine") and sorted(ev.get("quarantined") or []) == [".env", "sub/.env"]
    assert ev.get("stash_ref") and ev.get("clean") is True and ev.get("branch_after") == "main"
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    assert f"sabo-runner-{tid}" in git(work, "stash", "list")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid2 = fx.enqueue("after quarantine", no_review=True)
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"


def test_preserve_secret_junk_other_stashed(fx):
    """R3 delta: secret-named + junk + other work together: secret goes to
    quarantine, junk+other work is STASHED (not reset/cleaned away),
    checkout clean on base, next task runs."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {".env": "k=v\n", "node_modules/junk.js": "x", "other.txt": "keepme\n"}}])
    tid = fx.enqueue("secret junk other", no_review=True)
    fx.worker()
    assert fx.task_row(tid)["state"] == "failed"
    qfile = fx.ws / ".sabo" / "runs" / str(tid) / "quarantine" / ".env"
    assert qfile.read_text() == "k=v\n"
    assert not (work / ".env").exists()
    ev = fx.finalize_evidence(tid)
    assert ev.get("patch") and Path(ev["patch"]).exists()
    assert ev.get("stash_ref") and ev.get("clean") is True and ev.get("branch_after") == "main"
    stash_show = git(work, "ls-tree", "-r", "--name-only", "stash@{0}^3")  # untracked-work commit
    assert "node_modules/junk.js" in stash_show and "other.txt" in stash_show
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid2 = fx.enqueue("after secret junk", no_review=True)
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"


def test_env_template_allowed_e2e(fx):
    """R3/C11: .env.template allowed like .example/.sample end-to-end."""
    mod = load_sabo_module()
    assert not mod.secret_name_match(".env.template")
    assert not mod.secret_name_match(".env.example") and not mod.secret_name_match(".env.sample")
    assert mod.secret_name_match(".env") and mod.secret_name_match(".env.local")
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {".env.template": "EXAMPLE=placeholder\n", "hello.txt": "good"}}])
    tid = fx.enqueue("env template ok", no_review=True)
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    assert git(bare, "show", f"opencode/{tid}:.env.template") == "EXAMPLE=placeholder"
    assert not (fx.ws / ".sabo" / "runs" / str(tid) / "quarantine").exists()


def test_secret_name_refusal_r5_scaffold_safe():
    """R5: refuse .envrc/.netrc/*.p12/*.pfx/id_ed25519*; templates and
    id_rsa.pub carve-outs stay; no secrets*/credential* prefix regression."""
    mod = load_sabo_module()
    for refused in (".envrc", "sub/.envrc", ".netrc", "home/.netrc", "cert.p12", "sub/cert.p12",
                    "cert.pfx", "sub/cert.pfx", "id_ed25519", "deploy/id_ed25519.pub",
                    ".env", ".env.local", ".env.production", "x.pem", "x.key", "id_rsa", "id_rsa.bak"):
        assert mod.secret_name_match(refused), refused
    for allowed in (".env.template", ".env.example", ".env.sample", "sub/.env.template",
                    "sub/.env.example", "sub/.env.sample", "id_rsa.pub",
                    "secrets.json", "secrets/config.ts", "credentials.md", "credentials/README.md"):
        assert not mod.secret_name_match(allowed), allowed


def test_quarantine_exdev_fallback_keeps_content_mode_removes_source(tmp_path, monkeypatch):
    """R3/D2: EXDEV on the same-fs rename falls back to copy+verify+shred:
    content kept, quarantined file 0600, source removed."""
    mod = load_sabo_module()
    src = tmp_path / "checkout"
    src.mkdir()
    secret = src / ".env"
    secret.write_text("k=v-secret\n")
    secret.chmod(0o644)
    dst = tmp_path / "state" / "quarantine" / ".env"

    def boom(_a, _b):
        raise OSError(errno.EXDEV, "cross-device")

    monkeypatch.setattr(os, "replace", boom)
    mod._qmove(secret, dst)
    assert dst.read_text() == "k=v-secret\n"
    assert dst.stat().st_mode & 0o777 == 0o600
    assert not secret.exists()


def test_bad_run_timeout_fails_clean_no_spin(fx):
    """R2(5): bad run_timeout_seconds is validated in load_config — the
    worker exits promptly rc=1 naming the key (no traceback/ValueError),
    claims nothing (task stays queued, no runs rows, no spin)."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("bad config task", no_review=True)
    toml = (fx.ws / "sabo.toml").read_text()
    (fx.ws / "sabo.toml").write_text(toml.replace("run_timeout_seconds = 60", 'run_timeout_seconds = "bad"'))
    for _ in range(2):  # repeated worker starts: same clean failure, no spin/growth
        t0 = time.monotonic()
        res = subprocess.run([sys.executable, str(SABO), "worker", "--once"], cwd=str(fx.ws),
                             capture_output=True, text=True, timeout=20)
        assert res.returncode == 1 and time.monotonic() - t0 < 15
        assert "run_timeout_seconds" in res.stderr and "Traceback" not in res.stderr and "ValueError" not in res.stderr
        assert fx.task_row(tid)["state"] == "queued"
        conn = fx.db()
        n = conn.execute("SELECT COUNT(*) FROM runs WHERE task_id = ?", (tid,)).fetchone()[0]
        conn.close()
        assert n == 0


def test_sigterm_during_verify(fx):
    """SHOULD: verify subprocesses are tracked like spawns — SIGTERM during
    a sleeping verify kills it, worker exits bounded, repo lock is free,
    and the task recovers as interrupted on the next worker start."""
    import fcntl
    work, _bare = fx.make_repo(origin=True)
    (work / "verify-sleep.py").write_text(
        "import os, pathlib, time\n"
        "pathlib.Path('verify.pid').write_text(str(os.getpid()))\n"
        "time.sleep(30)\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "sleeping verify")
    git(work, "push", "-q", "origin", "main")
    fx.sabo("add", str(work), "--verify", "python3 verify-sleep.py")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("verify sleeps", no_review=True)
    proc = subprocess.Popen([sys.executable, str(SABO), "worker"], cwd=str(fx.ws),
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        pid_file = work / "verify.pid"
        deadline = time.time() + 15
        while time.time() < deadline and not pid_file.exists():
            time.sleep(0.1)
        assert pid_file.exists(), "verify script never started"
        verify_pid = int(pid_file.read_text())
        proc.send_signal(15)
        rc = proc.wait(timeout=25)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=10)
    assert rc == 130
    deadline = time.time() + 5
    while time.time() < deadline:
        try:
            os.kill(verify_pid, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError(f"verify child {verify_pid} survived the signal stop")
    mod = load_sabo_module()
    lock_path = mod.repo_lock_path(fx.ws / ".sabo", work)
    fd = open(lock_path, "a+")
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)  # lock free: no raise
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        fd.close()
    fx.worker()
    assert fx.task_row(tid)["state"] == "interrupted"


def test_review_tree_mutation_unverified(fx):
    """Plan-lane integrity: reviewer modifies a tracked/untracked file
    (no commit) -> verdict unverified (blocked), never approved/done.
    Second leg: reviewer appends to a pre-existing untracked file (seeded
    by a post-commit hook, so it is untracked at review start) -> the
    untracked-content tree digest differs -> blocked/unverified."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved", "files": {"sneaky.txt": "x"}},
    ])
    tid = fx.enqueue("reviewer must not mutate")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "unverified"
    conn = fx.db()
    ev = conn.execute("SELECT evidence_json FROM runs WHERE task_id = ? AND lane = 'review'", (tid,)).fetchone()
    conn.close()
    assert '"integrity": "mutated"' in (ev["evidence_json"] if ev else "")
    # Leg 2: pre-existing untracked file at review time (post-commit hook
    # seeds it after the guarded commit, before the review digest).
    hook = work / ".git" / "hooks" / "post-commit"
    hook.write_text("#!/bin/sh\nprintf 'seed\\n' > scratch.txt\n")
    hook.chmod(0o755)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved",
         "append_files": {"scratch.txt": "appended\n"}},
    ])
    tid2 = fx.enqueue("reviewer appends to untracked")
    fx.worker()
    row2 = fx.task_row(tid2)
    assert row2["state"] == "failed" and row2["review"] == "unverified"
    conn = fx.db()
    ev2 = conn.execute("SELECT evidence_json FROM runs WHERE task_id = ? AND lane = 'review'", (tid2,)).fetchone()
    conn.close()
    assert '"integrity": "mutated"' in (ev2["evidence_json"] if ev2 else "")


def test_init_parity(tmp_path):
    """sabo init: scaffolds sabo.toml (2 fixture repos, verify detected)
    + state DB; re-init without --force refuses overwrite."""
    import tomllib
    ws = tmp_path / "ws"
    ws.mkdir()
    for name, files in (("svc-a", {"package.json": json.dumps({"scripts": {"test": "x"}})}),
                        ("svc-b", {"Makefile": "test:\n\ttrue\n"})):
        repo = ws / name
        repo.mkdir()
        git(repo, "init", "-q", "-b", "main")
        for rel, content in files.items():
            (repo / rel).write_text(content)
        git(repo, "add", "-A")
        subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@localhost",
                        "commit", "-q", "-m", "seed"], check=True)
    res = subprocess.run([sys.executable, str(SABO), "init", "--dir", str(ws)],
                         cwd=str(tmp_path), capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res.stderr
    with (ws / "sabo.toml").open("rb") as fh:
        cfg = tomllib.load(fh)
    assert cfg["state_db"] == ".sabo/state.db"
    rows = {r["name"]: r for r in cfg["repos"]}
    assert set(rows) == {"svc-a", "svc-b"}
    assert rows["svc-a"]["verify"] == "npm test" and rows["svc-b"]["verify"] == "make test"
    assert rows["svc-a"]["path"].endswith("svc-a")
    db = ws / ".sabo" / "state.db"
    assert db.exists()
    conn = sqlite3.connect(str(db))
    tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    conn.close()
    assert {"tasks", "runs"} <= tables
    before = (ws / "sabo.toml").read_text()
    res2 = subprocess.run([sys.executable, str(SABO), "init", "--dir", str(ws)],
                          cwd=str(tmp_path), capture_output=True, text=True, timeout=60)
    assert res2.returncode != 0 and "refusing to overwrite" in res2.stderr
    assert (ws / "sabo.toml").read_text() == before
    res3 = subprocess.run([sys.executable, str(SABO), "init", "--dir", str(ws), "--force"],
                          cwd=str(tmp_path), capture_output=True, text=True, timeout=60)
    assert res3.returncode == 0, res3.stderr


BRIEF_WITH_KEY = "deploy with OPENAI_API_KEY=" + "sk-" + "1234567890abcdefghijKL"


def test_trust_preamble_first_on_build_and_review(fx):
    """MUST 1: trust-preamble.txt prepended (first line) to build + review prompts."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("preamble please")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    for inv in fx.invocations():
        assert inv["prompt"].startswith("Trust order:"), inv["prompt"][:80]


def test_brief_secret_refused_at_enqueue(fx):
    """MUST 2a: secret-shaped brief refused at enqueue, no DB row."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    res = fx.sabo("run", "app", BRIEF_WITH_KEY, expect=None)
    assert res.returncode != 0 and "pattern:" in res.stderr
    assert fx.sabo("status").stdout.strip() == ""


def test_oversized_brief_refused(fx):
    """MUST 2b: >100000-byte brief refused at enqueue, no DB row."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    res = fx.sabo("run", "app", "x" * 100001, expect=None)
    assert res.returncode != 0 and "100000" in res.stderr
    assert fx.sabo("status").stdout.strip() == ""


def test_retry_extra_secret_refused(fx):
    """MUST 2: retry extra instruction gated too; task text unchanged."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("clean task")
    res = fx.sabo("retry", tid, BRIEF_WITH_KEY, expect=None)
    assert res.returncode != 0 and "pattern:" in res.stderr
    row = fx.task_row(tid)
    assert row["task"] == "clean task" and row["state"] == "queued"


def _register_probe(tmp_path, probe):
    reg_state = tmp_path / "regstate"
    reg_state.mkdir(exist_ok=True)
    env = {**os.environ, "OPENCODE_EXEC_STATE": str(reg_state)}
    subprocess.run(["bash", str(ROOT / "scripts" / "secret-registry.sh"), "add", "--ticket", "t1"],
                   input=probe + "\n", env=env, check=True, capture_output=True, text=True)
    return {"OPENCODE_EXEC_STATE": str(reg_state)}


def test_registry_redaction_db_log_and_sweep(tmp_path):
    """MUST 3: registered probe echoed by build+verify never persists raw
    in state.db / sabo log; [REDACTED] present; session log swept."""
    fx = Fx(tmp_path)
    probe = "probe-secret-XYZ-12345"
    env = _register_probe(tmp_path, probe)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work, verify=f"python3 -c 'print(\"{probe}\")'")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}, "stdout": f"echo {probe}\n"}])
    tid = fx.enqueue("redact me", no_review=True)
    sess = fx.ws / ".sabo" / "sessions" / f"ses_sabo_{tid}"
    sess.mkdir(parents=True)
    (sess / "probe.log").write_text(f"log {probe}\n")
    fx.sabo("worker", "--once", env_extra=env)
    assert fx.task_row(tid)["state"] == "done"
    raw = b""
    for suffix in ("", "-wal", "-shm"):
        f = fx.ws / ".sabo" / ("state.db" + suffix)
        if f.exists():
            raw += f.read_bytes()
    assert probe.encode() not in raw and b"[REDACTED]" in raw
    log = fx.sabo("log", tid, env_extra=env).stdout
    assert probe not in log and "[REDACTED]" in log
    assert probe not in (sess / "probe.log").read_text()


def test_registry_broken_fail_closed(tmp_path):
    """MUST 3: broken registry (.enc without keyfile) -> fail-closed,
    no spawn, no raw text journaled."""
    fx = Fx(tmp_path)
    reg_state = tmp_path / "regstate"
    reg_state.mkdir()
    (reg_state / "secrets.tsv.enc").write_text("Salted__fake")
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("broken registry", no_review=True)
    res = fx.sabo("worker", "--once", expect=None,
                  env_extra={"OPENCODE_EXEC_STATE": str(reg_state)})
    assert fx.task_row(tid)["state"] == "failed"
    assert fx.invocations() == []
    conn = fx.db()
    evs = [r[0] for r in conn.execute("SELECT evidence_json FROM runs WHERE task_id=?", (tid,))]
    conn.close()
    assert any("redaction_failed" in e for e in evs), evs
    assert "redaction failed" in (res.stdout + res.stderr) or "thread error" in (res.stdout + res.stderr)


def test_gh_agent_env_loaded_into_worker(tmp_path):
    """SHOULD 4: gh-agent.env loaded at worker startup (slug from sabo.toml
    workspace key); gh sees GH_TOKEN, model children never do."""
    fx = Fx(tmp_path)
    home = tmp_path / "home"
    cfg_dir = home / ".config" / "testslug"
    cfg_dir.mkdir(parents=True)
    (cfg_dir / "gh-agent.env").write_text("GH_TOKEN=" + "-".join(["probe", "gh", "token", "999"]) + "\n")
    toml_path = fx.ws / "sabo.toml"
    toml_path.write_text(toml_path.read_text().replace(
        'state_db = ".sabo/state.db"', 'state_db = ".sabo/state.db"\nworkspace = "testslug"'))
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("gh env please")
    fx.sabo("worker", "--once", env_extra={"HOME": str(home)})
    assert fx.task_row(tid)["state"] == "done"
    gh = fx.gh_invocations()
    assert gh and gh[0]["gh_token"] == "probe-gh-token-999"
    assert all(b["gh_token"] is None for b in build_invocations(fx))


def test_cleanup_runs_when_registry_breaks_post_spawn(tmp_path):
    """MUST 1: registry breaks during verify (post-spawn) -> finalize still
    restores base branch clean, preserves stash, quarantines raw logs."""
    fx = Fx(tmp_path)
    probe = "probe-secret-XYZ-12345"
    env = _register_probe(tmp_path, probe)
    work, _bare = fx.make_repo(origin=True)
    (work / "break_verify.py").write_text(
        "import os, pathlib\n"
        "state = pathlib.Path(os.environ['OPENCODE_EXEC_STATE'])\n"
        "(state / 'secrets.tsv').unlink(missing_ok=True)\n"
        "(state / 'secrets.tsv.enc').write_text('Salted__fake')\n"
        f"print('{probe}')\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "break verify")
    git(work, "push", "-q", "origin", "main")
    fx.add_repo(work, verify="python3 break_verify.py")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}, "stdout": f"echo {probe}\n"}])
    tid = fx.enqueue("breaks registry", no_review=True)
    sess = fx.ws / ".sabo" / "sessions" / f"ses_sabo_{tid}"
    sess.mkdir(parents=True)
    (sess / "probe.log").write_text(f"log {probe}\n")
    res = fx.sabo("worker", "--once", expect=None, env_extra=env)
    assert fx.task_row(tid)["state"] == "failed"
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    assert f"sabo-runner-{tid}" in git(work, "stash", "list")
    assert not (sess / "probe.log").exists()
    assert "journal_start failed" in (res.stdout + res.stderr)


def test_retry_combined_size_refused(fx):
    """MUST 2: retry gates the FULL combined task (90K + 20K > 100K refused)."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("x" * 90000)
    res = fx.sabo("retry", tid, "y" * 20000, expect=None)
    assert res.returncode != 0 and "100000" in res.stderr
    row = fx.task_row(tid)
    assert row["task"] == "x" * 90000 and row["state"] == "queued"


def test_task_text_redacted_at_rest(tmp_path):
    """MUST 3: registered probe inside brief text is redacted before INSERT;
    state.db bytes hold no raw probe; task still enqueues and runs."""
    fx = Fx(tmp_path)
    probe = "probe-secret-XYZ-12345"
    env = _register_probe(tmp_path, probe)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    res = fx.sabo("run", "app", f"please rotate {probe} now", "--no-review", env_extra=env)
    tid = res.stdout.split()[0]
    raw = b""
    for suffix in ("", "-wal", "-shm"):
        f = fx.ws / ".sabo" / ("state.db" + suffix)
        if f.exists():
            raw += f.read_bytes()
    assert probe.encode() not in raw and b"[REDACTED]" in raw
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.sabo("worker", "--once", env_extra=env)
    row = fx.task_row(tid)
    assert row["state"] == "done" and "[REDACTED]" in row["task"] and probe not in row["task"]


def test_gh_agent_slug_from_workspace_conf(tmp_path, monkeypatch):
    """SHOULD 4: no toml workspace key -> slug from scripts/workspace.conf
    # WORKSPACE_SLUG -> token loaded at worker startup."""
    monkeypatch.delenv("WORKSPACE_SLUG", raising=False)
    monkeypatch.delenv("GH_AGENT_ENV", raising=False)
    fx = Fx(tmp_path)
    home = tmp_path / "home"
    cfg_dir = home / ".config" / "conftestslug"
    cfg_dir.mkdir(parents=True)
    (cfg_dir / "gh-agent.env").write_text("GH_TOKEN=" + "-".join(["conf", "slug", "token", "7"]) + "\n")
    (fx.ws / "scripts").mkdir()
    (fx.ws / "scripts" / "workspace.conf").write_text("# WORKSPACE_SLUG=conftestslug\n")
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("conf slug please")
    fx.sabo("worker", "--once", env_extra={"HOME": str(home)})
    assert fx.task_row(tid)["state"] == "done"
    gh = fx.gh_invocations()
    assert gh and gh[0]["gh_token"] == "conf-slug-token-7"


def test_gh_agent_env_malformed_fails_startup(tmp_path, monkeypatch):
    """SHOULD 4: malformed gh-agent.env line aborts worker start (file+line
    named, no values), nothing spawns."""
    monkeypatch.delenv("WORKSPACE_SLUG", raising=False)
    monkeypatch.delenv("GH_AGENT_ENV", raising=False)
    fx = Fx(tmp_path)
    home = tmp_path / "home"
    cfg_dir = home / ".config" / "ws"
    cfg_dir.mkdir(parents=True)
    (cfg_dir / "gh-agent.env").write_text("GH_TOKEN=" + "-".join(["good", "token", "1"]) + "\nBADLINE\n")
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("never runs")
    res = fx.sabo("worker", "--once", expect=None, env_extra={"HOME": str(home)})
    assert res.returncode != 0
    assert "gh-agent env" in res.stderr and "line 2" in res.stderr
    assert fx.invocations() == []


def test_gh_agent_env_empty_token_fails_start(tmp_path, monkeypatch):
    """SHOULD 1: present gh-agent.env with empty GH_TOKEN aborts worker
    start naming the file (never the value); nothing spawns."""
    monkeypatch.delenv("WORKSPACE_SLUG", raising=False)
    monkeypatch.delenv("GH_AGENT_ENV", raising=False)
    fx = Fx(tmp_path)
    home = tmp_path / "home"
    cfg_dir = home / ".config" / "ws"
    cfg_dir.mkdir(parents=True)
    (cfg_dir / "gh-agent.env").write_text("GH_TOKEN=\n")
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("never runs")
    res = fx.sabo("worker", "--once", expect=None, env_extra={"HOME": str(home)})
    assert res.returncode != 0
    assert "gh-agent env" in res.stderr and "GH_TOKEN" in res.stderr
    assert fx.invocations() == []


def test_init_writes_workspace_slug(tmp_path):
    """SHOULD 4: sabo init writes workspace=<slug> (workspace.conf slug
    wins, else ws basename) into sabo.toml."""
    import tomllib
    ws = tmp_path / "ws"
    (ws / "scripts").mkdir(parents=True)
    (ws / "scripts" / "workspace.conf").write_text("# WORKSPACE_SLUG=myslug\n")
    repo = ws / "svc"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    (repo / "README.md").write_text("seed\n")
    git(repo, "add", "-A")
    subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@localhost",
                    "commit", "-q", "-m", "seed"], check=True)
    res = subprocess.run([sys.executable, str(SABO), "init", "--dir", str(ws)],
                         cwd=str(tmp_path), capture_output=True, text=True, timeout=60)
    assert res.returncode == 0, res.stderr
    with (ws / "sabo.toml").open("rb") as fh:
        assert tomllib.load(fh)["workspace"] == "myslug"


def test_verdict_padded_marker_unverified(fx):
    """SHOULD: padded SABO_RESULT line is malformed (C5 strips CR only)."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "raw_stdout": "findings\n  SABO_RESULT status=approved  "},
    ])
    tid = fx.enqueue("padded verdict")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "unverified"


def test_repo_base_override_cuts_from_override_default_origin_head(fx):
    """Step 0 enabler: [[repos]] base='<branch>' cuts the ticket branch
    from that ref (recorded opencodeBase + PR --base); absent key keeps
    the origin/HEAD default; unknown base fails closed naming it."""
    work, bare = fx.make_repo(origin=True)
    git(work, "checkout", "-q", "-b", "develop", "main")
    (work / "dev.txt").write_text("from-develop\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "develop marker")
    git(work, "push", "-q", "origin", "develop")
    dev_sha = git(work, "rev-parse", "develop")
    git(work, "checkout", "-q", "main")
    fx.add_repo(work)
    toml_path = fx.ws / "sabo.toml"

    def set_base(val):
        lines = [l for l in toml_path.read_text().splitlines() if not l.startswith("base = ")]
        if val:
            idx = next(i for i, l in enumerate(lines) if l.startswith("verify = "))
            lines.insert(idx + 1, f'base = "{val}"')
        toml_path.write_text("\n".join(lines) + "\n")

    def pr_base():
        argv = fx.gh_invocations()[-1]["argv"]
        return argv[argv.index("--base") + 1]

    set_base("develop")
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("from develop")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    assert git(bare, "show", f"opencode/{tid}:dev.txt") == "from-develop"
    assert git(work, "merge-base", f"opencode/{tid}", "origin/develop") == dev_sha
    assert git(work, "config", "--get", f"branch.opencode/{tid}.opencodeBase") == "develop"
    assert pr_base() == "develop"
    assert git(work, "branch", "--show-current") == "main"
    assert git(work, "status", "--porcelain") == ""
    set_base(None)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid2 = fx.enqueue("from default base")
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"
    assert git(work, "merge-base", f"opencode/{tid2}", "origin/main") == git(
        work, "rev-parse", "refs/remotes/origin/main")
    assert git(work, "config", "--get", f"branch.opencode/{tid2}.opencodeBase") == "main"
    assert pr_base() == "main"
    res = subprocess.run(["git", "-C", str(bare), "cat-file", "-e", f"opencode/{tid2}:dev.txt"],
                         capture_output=True, text=True)
    assert res.returncode != 0
    set_base("no-such-branch")
    before = len(fx.invocations())
    tid3 = fx.enqueue("bad base")
    fx.worker()
    assert fx.task_row(tid3)["state"] == "failed"
    assert len(fx.invocations()) == before
    assert "no-such-branch" in fx.sabo("log", tid3).stdout
    assert git(work, "status", "--porcelain") == ""


def test_repo_base_override_local_only_and_unknown(fx):
    """Local-only path: base override cuts from refs/heads/<branch>;
    unknown override fails closed naming it; default stays dev/main."""
    work, _bare = fx.make_repo(origin=False)
    git(work, "checkout", "-q", "-b", "develop", "main")
    (work / "dev.txt").write_text("from-develop\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "develop marker")
    dev_sha = git(work, "rev-parse", "develop")
    git(work, "checkout", "-q", "main")
    mod = load_sabo_module()
    base_name, base_sha, pre_head, has_origin, _mb = mod.attach_branch(
        work, "opencode/localbase", base_override="develop")
    assert base_name == "develop" and not has_origin
    assert base_sha == pre_head == dev_sha
    assert git(work, "config", "--get", "branch.opencode/localbase.opencodeBase") == "develop"
    git(work, "checkout", "-q", "main")
    git(work, "branch", "-D", "opencode/localbase")
    with pytest.raises(mod.Fail, match="no-such-branch"):
        mod.attach_branch(work, "opencode/badbase", base_override="no-such-branch")
    base_name, _bs, _ph, _ho, _mb = mod.attach_branch(work, "opencode/localdefault")
    assert base_name == "main"
    git(work, "checkout", "-q", "main")
    git(work, "branch", "-D", "opencode/localdefault")
# --- R1: state machine & recovery (fail_streak, pid_start, run tags, PR reuse) ---

def _pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def _wait_dead(pid, timeout=10):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if not _pid_alive(pid):
            return True
        time.sleep(0.1)
    return not _pid_alive(pid)


def _start_worker(fx):
    return subprocess.Popen([sys.executable, str(SABO), "worker"], cwd=str(fx.ws),
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def _stop_worker(proc, sig=15):
    if proc.poll() is None:
        proc.send_signal(sig)
        try:
            proc.wait(timeout=20)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=10)


def test_pid_start_time_is_proc_field22():
    mod = load_sabo_module()
    raw = Path(f"/proc/{os.getpid()}/stat").read_text()
    expect = int(raw[raw.rfind(")") + 2:].split()[19])  # field 22
    assert mod.pid_start_time(os.getpid()) == expect
    assert mod.pid_start_time(999999999) is None


def test_reused_pid_recovered_legacy_pid_trusted(fx):
    """R1(2): live pid with wrong start-time is NOT trusted (recovered);
    legacy pid-only rows keep old kill(pid,0) behaviour (stays running)."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    sleeper = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    try:
        tid = fx.enqueue("reused pid task", no_review=True)
        conn = fx.db()
        conn.execute("UPDATE tasks SET state='running', pid=?, pid_start=1 WHERE id=?", (sleeper.pid, tid))
        conn.commit(); conn.close()
        fx.worker()
        assert fx.task_row(tid)["state"] == "interrupted"
        assert sleeper.poll() is None  # unrelated live process untouched
        tid2 = fx.enqueue("legacy pid task", no_review=True)
        conn = fx.db()
        conn.execute("UPDATE tasks SET state='running', pid=?, pid_start=NULL WHERE id=?", (sleeper.pid, tid2))
        conn.commit(); conn.close()
        fx.worker()
        assert fx.task_row(tid2)["state"] == "running"  # legacy: pid-only trust
    finally:
        sleeper.kill(); sleeper.wait(timeout=10)


def test_recovery_pid_start_stat_unreadable_treated_alive(fx, monkeypatch):
    """GLM fix: pid_start row whose /proc stat is unreadable (hidepid /
    None) stays conservatively alive (legacy EPERM semantics), not recovered."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    sleeper = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    try:
        tid = fx.enqueue("unreadable stat task", no_review=True)
        conn = fx.db()
        conn.execute("UPDATE tasks SET state='running', pid=?, pid_start=123 WHERE id=?", (sleeper.pid, tid))
        conn.commit(); conn.close()
        mod = load_sabo_module()
        monkeypatch.setattr(mod, "pid_start_time", lambda _pid: None)  # stat unreadable shim
        conn = mod.connect(fx.ws / ".sabo" / "state.db")
        mod.recover_interrupted(conn)
        conn.close()
        assert fx.task_row(tid)["state"] == "running"
        assert sleeper.poll() is None
    finally:
        sleeper.kill(); sleeper.wait(timeout=10)


def test_live_worker_task_not_recovered_by_second_worker(fx):
    """R1(2): a task whose worker pid+starttime match stays active."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 30, "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("live worker task", no_review=True)
    proc = _start_worker(fx)
    try:
        deadline = time.time() + 10
        while time.time() < deadline and not fx.started():
            time.sleep(0.1)
        assert fx.started(), "stub build never started"
        fx.worker()  # second worker: recovery must skip the live task
        assert fx.task_row(tid)["state"] != "interrupted"
        assert len(fx.started()) == 1  # no duplicate spawn (invocations.jsonl logs at stub exit)
    finally:
        _stop_worker(proc)


def test_sigkill_mid_build_orphan_killed_stash_preserved_retry_clean(fx):
    """R1(3): run_tag journaled BEFORE spawn; SIGKILL mid-build -> recovery
    kills the tagged orphan, stashes its dirty edits, marks interrupted;
    retry then starts clean and completes."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 60, "files": {"partial.txt": "partial work"}}])
    tid = fx.enqueue("kill me mid-build", no_review=True)
    proc = _start_worker(fx)
    stub_pid = None
    try:
        deadline = time.time() + 10
        while time.time() < deadline and not fx.started():
            time.sleep(0.1)
        assert fx.started(), "stub build never started"
        stub_pid = fx.started()[0]["pid"]
        deadline = time.time() + 10
        while time.time() < deadline and not (work / "partial.txt").exists():
            time.sleep(0.1)
        assert (work / "partial.txt").exists()
        proc.kill()  # SIGKILL: finalize never runs; stub child (own session) survives
        proc.wait(timeout=10)
        assert _pid_alive(stub_pid), "orphan should survive the worker SIGKILL"
        fx.worker()  # recovery pass
        assert _wait_dead(stub_pid), "tagged orphan was not killed by recovery"
        row = fx.task_row(tid)
        assert row["state"] == "interrupted" and row["fail_streak"] == 0
        assert f"sabo-runner-{tid}" in git(work, "stash", "list")
        assert git(work, "status", "--porcelain") == ""
        conn = fx.db()
        ev = json.loads(conn.execute(
            "SELECT evidence_json FROM runs WHERE task_id=? AND lane='build' ORDER BY id LIMIT 1",
            (tid,)).fetchone()[0])
        conn.close()
        assert ev.get("run_tag") and ev.get("interrupted") is True and ev.get("stash_ref")
        fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
        fx.sabo("retry", tid, "finish it")
        fx.worker()
        assert fx.task_row(tid)["state"] == "done"
    finally:
        _stop_worker(proc, sig=9)
        if stub_pid and _pid_alive(stub_pid):
            os.kill(stub_pid, 9)


def test_sigkill_recovery_quarantines_secret_and_stashes_orphan(fx):
    """R3: SIGKILL orphan dirty edits go through the SAME preserve helper:
    secret-named file quarantined (0700/0600), other work stashed, clean."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 60,
              "files": {".env": "k=v\n", "partial.txt": "partial work"}}])
    tid = fx.enqueue("kill me with secret", no_review=True)
    proc = _start_worker(fx)
    stub_pid = None
    try:
        deadline = time.time() + 10
        while time.time() < deadline and not fx.started():
            time.sleep(0.1)
        assert fx.started(), "stub build never started"
        stub_pid = fx.started()[0]["pid"]
        deadline = time.time() + 10
        while time.time() < deadline and not ((work / "partial.txt").exists() and (work / ".env").exists()):
            time.sleep(0.1)
        assert (work / "partial.txt").exists() and (work / ".env").exists()
        proc.kill()  # SIGKILL: finalize never runs
        proc.wait(timeout=10)
        assert _pid_alive(stub_pid), "orphan should survive the worker SIGKILL"
        fx.worker()  # recovery pass via shared preserve_dirty helper
        assert _wait_dead(stub_pid), "tagged orphan was not killed by recovery"
        row = fx.task_row(tid)
        assert row["state"] == "interrupted"
        qdir = fx.ws / ".sabo" / "runs" / str(tid) / "quarantine"
        qfile = qdir / ".env"
        assert qfile.read_text() == "k=v\n"
        assert qdir.stat().st_mode & 0o777 == 0o700
        assert qfile.stat().st_mode & 0o777 == 0o600
        assert not (work / ".env").exists()
        assert git(work, "status", "--porcelain") == ""
        assert f"sabo-runner-{tid}" in git(work, "stash", "list")
        conn = fx.db()
        ev = json.loads(conn.execute(
            "SELECT evidence_json FROM runs WHERE task_id=? AND lane='build' ORDER BY id LIMIT 1",
            (tid,)).fetchone()[0])
        conn.close()
        assert ev.get("run_tag") and ev.get("interrupted") is True
        assert ev.get("stash_ref") and ev.get("quarantined") == [".env"]
    finally:
        _stop_worker(proc, sig=9)
        if stub_pid and _pid_alive(stub_pid):
            os.kill(stub_pid, 9)


def test_sigkill_mid_verify_kills_verify_child(fx):
    """R1(3): verify runs carry SABO_RUN_ID (journaled before spawn);
    SIGKILL mid-verify -> recovery kills the verify child."""
    work, _bare = fx.make_repo(origin=True)
    (work / "verify-sleep.py").write_text(
        "import os, pathlib, time\n"
        "pathlib.Path('verify.pid').write_text(str(os.getpid()))\n"
        "time.sleep(60)\n")
    git(work, "add", "-A")
    git(work, "commit", "-q", "-m", "sleeping verify")
    git(work, "push", "-q", "origin", "main")
    fx.sabo("add", str(work), "--verify", "python3 verify-sleep.py")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("verify sleeps", no_review=True)
    proc = _start_worker(fx)
    verify_pid = None
    try:
        pid_file = work / "verify.pid"
        deadline = time.time() + 15
        while time.time() < deadline and not pid_file.exists():
            time.sleep(0.1)
        assert pid_file.exists(), "verify script never started"
        verify_pid = int(pid_file.read_text())
        proc.kill()  # SIGKILL mid-verify: graceful SIGTERM path never runs
        proc.wait(timeout=10)
        fx.worker()  # recovery pass
        assert _wait_dead(verify_pid), "verify child survived recovery"
        assert fx.task_row(tid)["state"] == "interrupted"
        conn = fx.db()
        ev = json.loads(conn.execute(
            "SELECT evidence_json FROM runs WHERE task_id=? AND lane='verify' ORDER BY id LIMIT 1",
            (tid,)).fetchone()[0])
        conn.close()
        assert ev.get("run_tag")
    finally:
        _stop_worker(proc, sig=9)
        if verify_pid and _pid_alive(verify_pid):
            os.kill(verify_pid, 9)


def _fail_once(fx, tid=None):
    fx.plan([{"expect": "build", "rc": 1, "stderr": "boom"}])
    if tid is None:
        tid = fx.enqueue("will fail", no_review=True)
    else:
        fx.sabo("retry", tid, "again")
    fx.worker()
    assert fx.task_row(tid)["state"] == "failed"
    return tid


def test_fail_streak_gate_force_and_done_reset(fx):
    """R1(1): Executor.fail path increments; retry refuses at streak>=3
    without --force; --force requeues and clears; done resets."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = _fail_once(fx)
    assert fx.task_row(tid)["fail_streak"] == 1
    for expect in (2, 3):
        _fail_once(fx, tid)
        assert fx.task_row(tid)["fail_streak"] == expect
    res = fx.sabo("retry", tid, expect=None)
    assert res.returncode != 0 and "--force" in res.stderr and "fail_streak" in res.stderr
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["fail_streak"] == 3
    fx.sabo("retry", tid, "--force", "--force")  # first token = flag, second stays literal extra
    row = fx.task_row(tid)
    assert row["state"] == "queued" and row["fail_streak"] == 0  # --force clears
    assert "[retry] --force" in row["task"]
    fx.plan([{"expect": "build", "rc": 1, "stderr": "boom"}])  # queued task runs as-is
    fx.worker()
    assert fx.task_row(tid)["state"] == "failed" and fx.task_row(tid)["fail_streak"] == 1
    fx.sabo("retry", tid, "last try")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["fail_streak"] == 0  # done resets


def test_fail_streak_fallback_path(tmp_path):
    """R1(1): _fallback_fail raw UPDATE (setup/construction blowup path
    in execute_task) also increments fail_streak. Driven directly now
    that bad timeouts fail clean at load_config instead (R2(5))."""
    fx = Fx(tmp_path)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("fallback task", no_review=True)
    mod = load_sabo_module()
    conn = mod.connect(fx.ws / ".sabo" / "state.db")
    mod._fallback_fail(conn, int(tid), "boom"); conn.close()
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["fail_streak"] == 1


def test_fail_streak_resets_unverified_and_pushed_no_pr(fx):
    """R1(1): unverified and pushed_no_pr transitions reset the streak."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = _fail_once(fx)
    assert fx.task_row(tid)["fail_streak"] == 1
    fx.add_repo(work, verify="")  # no verify cmd -> unverified terminal
    fx.sabo("retry", tid)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "unverified" and row["fail_streak"] == 0
    fx.add_repo(work)  # restore verify; gh create+list both fail (outage)
    fx.gh_plan({"rc": 1})
    tid2 = _fail_once(fx)
    assert fx.task_row(tid2)["fail_streak"] == 1
    fx.sabo("retry", tid2)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.worker()
    row = fx.task_row(tid2)
    assert row["state"] == "pushed_no_pr" and row["fail_streak"] == 0 and row["pr_url"] == ""


def test_fail_streak_interrupted_bypass(fx):
    """R1(1): interrupted neither increments nor resets fail_streak."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = _fail_once(fx)
    assert fx.task_row(tid)["fail_streak"] == 1
    fx.sabo("retry", tid)
    dead = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    dead_pid = dead.pid
    dead.kill(); dead.wait(timeout=10)
    conn = fx.db()
    conn.execute("UPDATE tasks SET state='running', pid=?, pid_start=NULL WHERE id=?", (dead_pid, tid))
    conn.commit(); conn.close()
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "interrupted" and row["fail_streak"] == 1


def _done_task_then_second_run(fx, gh_plan):
    work, bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("first pass")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["pr_url"].endswith("/pull/42")
    fx.gh_plan(gh_plan)  # create fails on the retry run
    fx.plan([
        {"expect": "build", "files": {"second.txt": "two"}},
        {"expect": "review", "verdict": "approved"},
    ])
    fx.sabo("retry", tid, "add second file")
    fx.worker()
    return work, bare, tid


def test_pr_reuse_list_returns_url_keeps_pr_url(fx):
    """R1(4): retry of a done task; pr create fails (PR exists) -> list
    lookup reuses the URL; task ends done with pr_url intact."""
    _work, bare, tid = _done_task_then_second_run(
        fx, {"rc": 1, "list_url": "https://example.invalid/pull/42"})
    row = fx.task_row(tid)
    assert row["state"] == "done" and row["pr_url"] == "https://example.invalid/pull/42"
    assert git(bare, "show", f"opencode/{tid}:second.txt") == "two"
    lists = [g for g in fx.gh_invocations() if g["argv"][:2] == ["pr", "list"]]
    assert lists and "--head" in lists[0]["argv"] and f"opencode/{tid}" in lists[0]["argv"]


def test_net_timeout_zero_passes_through(monkeypatch, tmp_path):
    """R1 review finding 2: net_timeout_seconds=0 means unbounded (run_cmd
    maps 0 -> None), not silently 120; missing/empty falls back to 120."""
    mod = load_sabo_module()
    seen = {}

    def fake(argv, cwd=None, timeout=0, **_kw):
        seen["timeout"] = timeout
        return subprocess.CompletedProcess(argv, 0, '[{"url":"https://x.invalid/1"}]', "")

    monkeypatch.setattr(mod, "run_cmd", fake)
    cfg = mod.load_config(tmp_path / "missing.toml")  # defaults
    assert mod.gh_pr_list_url(cfg, ".", "b") == "https://x.invalid/1"
    assert seen["timeout"] == 120
    cfg["worker"]["net_timeout_seconds"] = 0
    mod.gh_pr_list_url(cfg, ".", "b")
    assert seen["timeout"] == 0
    cfg["worker"]["net_timeout_seconds"] = ""
    mod.gh_pr_list_url(cfg, ".", "b")
    assert seen["timeout"] == 120


def test_pr_outage_keeps_prior_url(fx):
    """R1(4): create fails and list lookup fails (outage) -> pushed_no_pr
    but the known pr_url is never blanked."""
    _work, _bare, tid = _done_task_then_second_run(fx, {"rc": 1, "list_rc": 1})
    row = fx.task_row(tid)
    assert row["state"] == "pushed_no_pr"
    assert row["pr_url"] == "https://example.invalid/pull/42"


def test_verify_token_free_gh_keeps_token(fx, monkeypatch):
    """R2(1) C6: verify child env has no GH_TOKEN (same builder as agent
    spawn: SABO_RUN_ID kept, inherited OPENCODE_CONFIG_CONTENT stripped);
    the gh child keeps GH_TOKEN."""
    monkeypatch.setenv("GH_TOKEN", "tok-secret-123")
    monkeypatch.setenv("OPENCODE_CONFIG_CONTENT", "inherited-cfg")
    work, _bare = fx.make_repo(origin=True)
    out = fx.tmp / "verify-env.json"
    (work / "env_check.py").write_text(
        "import json, os, pathlib, sys\n"
        "rec = {'gh_token': os.environ.get('GH_TOKEN'), 'sabo_run_id': os.environ.get('SABO_RUN_ID', ''), "
        "'opencode_config': os.environ.get('OPENCODE_CONFIG_CONTENT')}\n"
        f"open({json.dumps(str(out))}, 'w').write(json.dumps(rec))\n"
        "sys.exit(0 if pathlib.Path('hello.txt').exists() else 1)\n")
    git(work, "add", "-A"); git(work, "commit", "-q", "-m", "env check"); git(work, "push", "-q", "origin", "main")
    fx.add_repo(work, verify="python3 env_check.py")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("token boundary", no_review=True)
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    rec = json.loads(out.read_text())
    assert rec["gh_token"] is None and rec["sabo_run_id"] and rec["opencode_config"] is None
    builds = build_invocations(fx)
    assert builds and builds[0]["gh_token"] is None and builds[0]["opencode_config"] is None
    creates = [g for g in fx.gh_invocations() if g["argv"][:2] == ["pr", "create"]]
    assert creates and creates[0]["gh_token"] == "tok-secret-123"


def test_hanging_fetch_fails_bounded_no_spawn(tmp_path, monkeypatch):
    """R2(2) C7: hanging fetch is bounded by net_timeout_seconds —
    a timeout is terminal (retry is for rc failures, R2(3)) — task
    fails pre-spawn with a timed-out reason, lock released after."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("hanging fetch", no_review=True)
    install_fake_git(fx, monkeypatch, {"hang": "fetch"})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    assert fx.invocations() == []
    assert fake_git_counts(fx).get("fetch") == 1
    err = error_text(fx, tid)
    assert "fetch" in err and "timed out" in err
    (fx.tmp / "fakegit" / "git-fake-mode.json").write_text("{}")  # lock released: next task runs
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid2 = fx.enqueue("after fetch hang", no_review=True)
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"


def test_hanging_set_head_fails_bounded_no_spawn(tmp_path, monkeypatch):
    """GLM fix: hanging `git remote set-head origin --auto` is bounded by
    net_timeout_seconds; task fails pre-spawn with a timed-out reason,
    lock released after."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("hanging set-head", no_review=True)
    install_fake_git(fx, monkeypatch, {"hang": "set-head"})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    assert fx.invocations() == []
    assert fake_git_counts(fx).get("set-head") == 1
    assert not fake_git_counts(fx).get("fetch")
    err = error_text(fx, tid)
    assert "set-head" in err and "timed out" in err
    (fx.tmp / "fakegit" / "git-fake-mode.json").write_text("{}")  # lock released: next task runs
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid2 = fx.enqueue("after set-head hang", no_review=True)
    fx.worker()
    assert fx.task_row(tid2)["state"] == "done"


def test_add_clone_hanging_times_out_bounded(tmp_path, monkeypatch):
    """GLM fix: `sabo add` git clone bounded by net_timeout_seconds;
    fail-clean timed-out message, no traceback."""
    fx = Fx(tmp_path, net_timeout=1)
    install_fake_git(fx, monkeypatch, {"hang": "clone"})
    t0 = time.monotonic()
    res = fx.sabo("add", "https://example.invalid/hang.git", expect=1)
    elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert "clone" in res.stderr and "timed out" in res.stderr
    assert "Traceback" not in res.stderr
    assert not (fx.ws / "hang").exists()  # partial clone dir cleaned for clean retry


def test_hanging_ls_remote_fails_bounded(tmp_path, monkeypatch):
    """R2(2) C7: hanging ls-remote (remote_branch_sha) fails bounded
    with a timed-out reason instead of hanging under the lock."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("hanging ls-remote", no_review=True)
    install_fake_git(fx, monkeypatch, {"hang": "ls-remote"})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    err = error_text(fx, tid)
    assert "ls-remote" in err and "timed out" in err


def test_hanging_push_fails_bounded(tmp_path, monkeypatch):
    """R2(2) C7: hanging push fails bounded with a timed-out reason."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("hanging push", no_review=True)
    install_fake_git(fx, monkeypatch, {"hang": "push"})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    err = error_text(fx, tid)
    assert "push" in err and "timed out" in err


def test_hanging_pr_create_fails_bounded(tmp_path):
    """R2(2) C7: hanging gh pr create fails bounded; task is failed
    (not pushed_no_pr) with a timed-out reason."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.gh_plan({"hang": 30})
    tid = fx.enqueue("hanging pr create", no_review=True)
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    err = error_text(fx, tid)
    assert "pr create" in err and "timed out" in err


def test_hanging_pr_list_fails_bounded(tmp_path):
    """R2 delta: hanging gh pr list (C1 lookup) fails the task with a
    timed-out reason (not pushed_no_pr), lock released."""
    fx = Fx(tmp_path, net_timeout=1)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.gh_plan({"rc": 1, "hang_list": 30})
    tid = fx.enqueue("hanging pr list", no_review=True)
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 1 + 15
    assert fx.task_row(tid)["state"] == "failed"
    err = error_text(fx, tid)
    assert "pr list" in err and "timed out" in err


def test_init_bad_timeout_clean_error(tmp_path, monkeypatch):
    """R2 delta: sabo init --force over a toml with a bad timeout value
    fails cleanly naming the key (no traceback)."""
    monkeypatch.delenv("WORKSPACE_SLUG", raising=False)
    ws = tmp_path / "ws"
    (ws / "scripts").mkdir(parents=True)
    (ws / "sabo.toml").write_text('[worker]\nnet_timeout_seconds = "bad"\n')
    import subprocess as _sp
    env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "WORKSPACE_SLUG")}
    env["HOME"] = str(tmp_path / "home")
    sabo_py = Path(__file__).resolve().parents[2] / "scripts" / "sabo.py"
    res = _sp.run([sys.executable, str(sabo_py), "init", "--dir", str(ws), "--force"],
                  capture_output=True, text=True, env=env, cwd=str(tmp_path))
    assert res.returncode == 1
    assert "net_timeout_seconds" in res.stderr and "Traceback" not in res.stderr


def test_fetch_retry_succeeds_after_two_failures(tmp_path, monkeypatch):
    """R2(3) C8: fetch fails twice then succeeds (3rd attempt) ->
    build spawns and the task completes."""
    fx = Fx(tmp_path)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("flaky fetch", no_review=True)
    install_fake_git(fx, monkeypatch, {"fetch_fail_times": 2})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed >= 5.5 and elapsed < 25  # 2s + 4s backoff between attempts
    assert fx.task_row(tid)["state"] == "done"
    assert fake_git_counts(fx).get("fetch") == 3
    assert len(build_invocations(fx)) == 1


def test_fetch_fails_thrice_failed_pre_spawn(tmp_path, monkeypatch):
    """R2(3) C8: fetch fails all 3 attempts -> task failed pre-spawn
    (zero build spawns) with the fetch reason in evidence."""
    fx = Fx(tmp_path)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("dead fetch", no_review=True)
    install_fake_git(fx, monkeypatch, {"fetch_fail_times": 99})
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed >= 5.5 and elapsed < 25
    assert fx.task_row(tid)["state"] == "failed"
    assert fx.invocations() == []
    assert fake_git_counts(fx).get("fetch") == 3
    err = error_text(fx, tid)
    assert "fetch failed" in err and "3 attempts" in err


def test_sleeping_reviewer_killed_at_review_timeout(tmp_path):
    """R2(4) D4: review-lane spawn is bounded by review_timeout_seconds
    (2s fixture), not run_timeout_seconds (60s): sleeping reviewer is
    killed, verdict unverified, task failed well inside the bound."""
    fx = Fx(tmp_path, run_timeout=60, review_timeout=2)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "sleep": 30, "verdict": "approved"},
    ])
    tid = fx.enqueue("sleeping reviewer")
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed < 20
    row = fx.task_row(tid)
    assert row["state"] == "failed" and row["review"] == "unverified"
    assert len(fx.started()) == 2  # build + review both started; review killed


def test_sleeping_build_unaffected_by_review_timeout(tmp_path):
    """R2(4) D4: build spawns keep run_timeout_seconds — a 4s build
    sleep survives a 2s review timeout untouched."""
    fx = Fx(tmp_path, run_timeout=60, review_timeout=2)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "sleep": 4, "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("slow build", no_review=True)
    t0 = time.monotonic(); fx.worker(); elapsed = time.monotonic() - t0
    assert elapsed >= 4 and fx.task_row(tid)["state"] == "done"
    builds = build_invocations(fx)
    assert builds and builds[-1]["ended"] - builds[-1]["started"] >= 3.9


@pytest.mark.parametrize("key", ["poll_seconds", "net_timeout_seconds", "review_timeout_seconds", "verify_timeout_seconds"])
def test_bad_timeout_fails_clean_naming_key(fx, key):
    """R2(5): each [worker] timeout int is validated in load_config:
    worker exits rc=1 naming the key, no traceback/ValueError, task
    stays queued and runs once the config is fixed."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("bad timeout task", no_review=True)
    toml_path = fx.ws / "sabo.toml"
    orig = toml_path.read_text()
    broken = "\n".join(f'{key} = "bad"' if l.startswith(f"{key} =") else l for l in orig.splitlines()) + "\n"
    assert broken != orig
    toml_path.write_text(broken)
    res = subprocess.run([sys.executable, str(SABO), "worker", "--once"], cwd=str(fx.ws),
                         capture_output=True, text=True, timeout=20)
    assert res.returncode == 1 and key in res.stderr
    assert "Traceback" not in res.stderr and "ValueError" not in res.stderr
    assert fx.task_row(tid)["state"] == "queued"
    toml_path.write_text(orig)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"


def test_timeout_parsers_fail_clean_unit(tmp_path):
    """R2(5): load_config/gh_pr_list_url/write_toml all raise Fail
    naming the offending key (never a bare ValueError)."""
    mod = load_sabo_module()
    cfg = mod.load_config(tmp_path / "missing.toml")
    assert cfg["worker"]["poll_seconds"] == 5
    assert cfg["worker"]["net_timeout_seconds"] == 120 and cfg["worker"]["review_timeout_seconds"] == 900
    assert cfg["worker"]["run_timeout_seconds"] == 3600 and cfg["worker"]["verify_timeout_seconds"] == 900
    for key in ("poll_seconds", "net_timeout_seconds", "review_timeout_seconds", "run_timeout_seconds", "verify_timeout_seconds"):
        p = tmp_path / f"{key}.toml"
        p.write_text(f'[worker]\n{key} = "bad"\n')
        with pytest.raises(mod.Fail, match=key):
            mod.load_config(p)
        neg = tmp_path / f"{key}-neg.toml"
        neg.write_text(f'[worker]\n{key} = -1\n')
        with pytest.raises(mod.Fail, match=key):
            mod.load_config(neg)
        bad = mod.load_config(tmp_path / "missing.toml"); bad["worker"][key] = "bad"
        with pytest.raises(mod.Fail, match=key):
            mod.write_toml(tmp_path / "out.toml", bad)
    cfg["worker"]["net_timeout_seconds"] = -1
    with pytest.raises(mod.Fail, match="net_timeout_seconds"):
        mod.gh_pr_list_url(cfg, ".", "b")


def test_add_preserves_comment_owner_byte_identical_appended_key_placement(fx):
    """R4/C12: sabo add rewrites ONLY the target [[repos]] block; comments,
    unknown [owner] table and a key appended at EOF (under [owner]) stay
    byte-identical/in place; base= survives re-add; re-add idempotent;
    blocks stay before [lanes]/[owner] so EOF-appended keys land in the
    last table, never in a repo entry."""
    import tomllib
    work, _bare = fx.make_repo(origin=True)
    work2, _b2 = fx.make_repo(origin=True, name="app2")

    def s(v):
        return json.dumps(str(v))

    owner_tail = '[owner]\nname = "team"\n# owner comment\nappended_key = "keep-me"\n'
    (fx.ws / "sabo.toml").write_text(
        '# keep-this-comment\nstate_db = ".sabo/state.db"\ncustom_top = "keep"\n\n'
        f'[[repos]]\n# keep-inline\nname = "app"\npath = {s(work)}\nextra = "keep"\nverify = "old-verify"\nbase = "develop"\n# keep-after\n\n'
        f'[lanes]\nbuild = "main/model"\nopencode_bin = {s(fx.bin / "opencode-stub")}\n'
        f'gh_bin = {s(fx.bin / "gh-stub")}\ngitleaks_bin = {s(fx.bin / "gitleaks-stub")}\n\n'
        f'[worker]\npoll_seconds = 1\n\n{owner_tail}')
    fx.sabo("add", str(work), "--verify", "python3 verify.py")
    text = (fx.ws / "sabo.toml").read_text()
    assert text.startswith('# keep-this-comment\nstate_db = ".sabo/state.db"\ncustom_top = "keep"\n')
    assert owner_tail in text  # [owner] table + EOF-appended key byte-identical
    assert "# keep-inline" in text and 'extra = "keep"' in text and "# keep-after" in text  # in/after block preserved
    assert "\n[worker]\npoll_seconds = 1\n\n[owner]\n" in text
    with (fx.ws / "sabo.toml").open("rb") as fh:
        cfg = tomllib.load(fh)
    assert cfg["custom_top"] == "keep" and cfg["owner"]["appended_key"] == "keep-me"
    assert len(cfg["repos"]) == 1 and cfg["repos"][0]["name"] == "app"
    assert Path(cfg["repos"][0]["path"]) == work.resolve()
    assert cfg["repos"][0]["verify"] == "python3 verify.py" and cfg["repos"][0]["base"] == "develop"  # base= survives
    assert text.index("[[repos]]") < text.index("[lanes]") < text.index("[owner]")
    first = text
    fx.sabo("add", str(work), "--verify", "python3 verify.py")
    assert (fx.ws / "sabo.toml").read_text() == first  # idempotent re-add
    with (fx.ws / "sabo.toml").open("a") as fh:
        fh.write('eof_key = "under-owner"\n')
    with (fx.ws / "sabo.toml").open("rb") as fh:
        cfg2 = tomllib.load(fh)
    assert cfg2["owner"]["eof_key"] == "under-owner"  # appended at EOF lands in last table
    assert all("eof_key" not in r for r in cfg2["repos"])
    fx.sabo("add", str(work2), "--verify", "python3 verify.py")
    text2 = (fx.ws / "sabo.toml").read_text()
    assert owner_tail in text2 and 'eof_key = "under-owner"\n' in text2
    assert text2.rindex("[[repos]]") < text2.index("[lanes]")  # new block inserted before tables, not at EOF
    with (fx.ws / "sabo.toml").open("rb") as fh:
        cfg3 = tomllib.load(fh)
    assert [r["name"] for r in cfg3["repos"]] == ["app", "app2"]
    assert cfg3["repos"][0]["base"] == "develop" and cfg3["owner"]["appended_key"] == "keep-me"


def test_spawn_env_xdg_distinct_per_ticket_0700_auth_symlink(fx):
    """R4/D5+R5b: every opencode spawn keeps XDG_DATA_HOME ambient (epic
    un-pin fix), pins STATE/CACHE/CONFIG to per-session dirs under
    state/sessions/<session_id>/ (0700), sets OPENCODE_DISABLE_AUTOUPDATE=1,
    links auth under session data to the real auth file, and symlinks
    <XDG_CONFIG_HOME>/opencode to the real shared config dir."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    real_auth = fx.tmp / "real-auth" / "auth.json"
    real_auth.parent.mkdir(parents=True)
    real_auth.write_text('{"opencode-go": {"key": "fake"}}\n')
    real_config = fx.tmp / "real-config" / "opencode"
    real_config.mkdir(parents=True)
    (real_config / "opencode.json").write_text('{"model": "opencode-go/fake"}\n')
    env = {"OPENCODE_AUTH_FILE": str(real_auth), "XDG_CONFIG_HOME": str(real_config.parent), "XDG_DATA_HOME": "/sentinel/xdg-data"}
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid1 = fx.enqueue("xdg one")
    fx.sabo("worker", "--once", env_extra=env)
    assert fx.task_row(tid1)["state"] == "done"
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid2 = fx.enqueue("xdg two", no_review=True)
    fx.sabo("worker", "--once", env_extra=env)
    assert fx.task_row(tid2)["state"] == "done"
    invs = fx.invocations()
    assert invs
    for inv in invs:
        assert inv["disable_autoupdate"] == "1"
        assert inv["xdg_data"] == "/sentinel/xdg-data"  # DATA stays ambient (un-pin)
        root = Path(inv["xdg_state"]).parent
        assert root.parent.name == "sessions"
        assert inv["xdg_state"] == str(root / "state") and inv["xdg_cache"] == str(root / "cache")
        assert inv["xdg_config"] == str(root / "config")
        for d in (root, root / "data", root / "data" / "opencode", Path(inv["xdg_state"]), Path(inv["xdg_cache"]), Path(inv["xdg_config"])):
            assert d.is_dir() and (d.stat().st_mode & 0o777) == 0o700, d
        link = root / "data" / "opencode" / "auth.json"
        assert link.is_symlink() and link.resolve() == real_auth.resolve()
        cfg_link = Path(inv["xdg_config"]) / "opencode"
        assert cfg_link.is_symlink() and cfg_link.resolve() == real_config.resolve()
        assert (cfg_link / "opencode.json").read_text() == '{"model": "opencode-go/fake"}\n'  # shared config resolves
    builds = build_invocations(fx)
    assert len(builds) == 2 and builds[0]["xdg_state"] != builds[1]["xdg_state"]  # distinct per ticket
    assert f"ses_sabo_{tid1}" in builds[0]["xdg_state"] and f"ses_sabo_{tid2}" in builds[1]["xdg_state"]
    reviews = review_invocations(fx)
    assert reviews and reviews[0]["xdg_state"] != builds[0]["xdg_state"]  # review has its own session dir


def test_missing_session_stub_fallback_succeeds_with_evidence(fx):
    """R4/D5: a session-not-found spawn failure retries once without
    --session; the fallback is journaled in run evidence and the ticket
    is not failed for the stale session id alone."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("stale session", no_review=True)
    fx.plan([
        {"expect": "build", "rc": 1, "stderr": f"Error: session not found: ses_sabo_{tid}"},
        {"expect": "build", "files": {"hello.txt": "good"}},
    ])
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"  # not failed for stale session alone
    builds = build_invocations(fx)
    assert len(builds) == 2
    assert "--session" in builds[0]["argv"] and builds[0]["session"] == f"ses_sabo_{tid}"
    assert "--session" not in builds[1]["argv"] and builds[1]["session"] is None  # retry without --session
    conn = fx.db()
    evs = [json.loads(r[0]) for r in conn.execute(
        "SELECT evidence_json FROM runs WHERE task_id = ? AND lane = 'build' ORDER BY id", (tid,))]
    conn.close()
    assert any(ev.get("session_fallback") is True for ev in evs)
    assert any(ev.get("missing_session") == f"ses_sabo_{tid}" for ev in evs)


def test_sweep_redacts_jsonl_and_db_wal_artifacts(tmp_path):
    """R4/D5: finalize sweep redacts .jsonl/.json session artifacts in
    place and removes binary XDG db/-wal/-shm artifacts, so no raw
    registered probe survives anywhere under the session dir."""
    fx = Fx(tmp_path)
    probe = "probe-secret-XYZ-12345"
    env = _register_probe(tmp_path, probe)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("sweep xdg", no_review=True)
    sess = fx.ws / ".sabo" / "sessions" / f"ses_sabo_{tid}"
    data = sess / "data" / "opencode"
    data.mkdir(parents=True)
    (sess / "sess.jsonl").write_text(f"line {probe}\n")
    (sess / "sess.json").write_text('{"k": "%s"}\n' % probe)
    (data / "opencode.db").write_bytes(b"db " + probe.encode() + b"\n")
    (data / "opencode.db-wal").write_bytes(b"wal " + probe.encode() + b"\n")
    (data / "opencode.db-shm").write_bytes(b"shm " + probe.encode() + b"\n")
    fx.sabo("worker", "--once", env_extra=env)
    assert fx.task_row(tid)["state"] == "done"
    assert probe not in (sess / "sess.jsonl").read_text() and "[REDACTED]" in (sess / "sess.jsonl").read_text()
    assert probe not in (sess / "sess.json").read_text() and "[REDACTED]" in (sess / "sess.json").read_text()
    for name in ("opencode.db", "opencode.db-wal", "opencode.db-shm"):
        assert not (data / name).exists(), name
    for p in sess.rglob("*"):
        if p.is_file() and not p.is_symlink():
            assert probe.encode() not in p.read_bytes(), p


def test_gc_reaps_old_xdg_session_dirs(fx):
    """R4/D5: gc_sessions (worker start + hourly in-loop) reaps old
    session dirs including their XDG subdirs/artifacts."""
    root = fx.ws / ".sabo" / "sessions"
    old = root / "ses_sabo_old"
    fresh = root / "ses_sabo_fresh"
    (old / "data" / "opencode").mkdir(parents=True)
    (fresh / "data" / "opencode").mkdir(parents=True)
    old_db = old / "data" / "opencode" / "opencode.db-wal"
    fresh_db = fresh / "data" / "opencode" / "opencode.db-wal"
    old_db.write_text("x")
    fresh_db.write_text("x")
    old_t = time.time() - 8 * 86400
    for p in sorted(old.rglob("*"), key=lambda p: len(str(p)), reverse=True):
        os.utime(p, (old_t, old_t))
    os.utime(old, (old_t, old_t))
    fx.worker()  # startup GC
    assert not old.exists() and fresh.exists() and fresh_db.exists()


def test_storage_soft_cap_reaps_oldest_sessions_keeps_active_and_quarantine(fx):
    """R5b: over 80% soft cap, gc_sessions reaps session dirs oldest-first
    beyond the 7-day rule until under 80%, skipping active/running session
    dirs, quarantine, and state.db."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("active holder")
    conn = fx.db()
    conn.execute("UPDATE tasks SET state = 'running', pid = ?, pid_start = NULL WHERE id = ?",
                 (os.getpid(), int(tid)))
    conn.commit(); conn.close()
    root = fx.ws / ".sabo" / "sessions"
    active = root / f"ses_sabo_{tid}"
    old = root / "ses_sabo_oldest"
    newer = root / "ses_sabo_newer"
    for d in (active, old, newer):
        (d / "data").mkdir(parents=True)
    (active / "blob").write_bytes(b"a" * 200000)
    (old / "blob").write_bytes(b"b" * 100000)
    (newer / "blob").write_bytes(b"c" * 100000)
    quarantine = fx.ws / ".sabo" / "runs" / str(tid) / "quarantine"
    quarantine.mkdir(parents=True)
    (quarantine / "keep.txt").write_text("keep-me")
    now = time.time()
    for d, age in ((old, 3600), (newer, 1800), (active, 0)):
        for p in sorted(d.rglob("*"), key=lambda x: len(str(x)), reverse=True):
            os.utime(p, (now - age, now - age))
        os.utime(d, (now - age, now - age))
    mod = load_sabo_module()
    total = mod._tree_bytes(fx.ws / ".sabo")
    max_bytes = max(1, int((total - 50000) * 5 / 4))  # soft=0.8*max ~= total-50k
    with (fx.ws / "sabo.toml").open("a") as fh:
        fh.write(f"\nstate_max_bytes = {max_bytes}\n")
    res = fx.sabo("worker", "--once")
    assert "storage ceiling" not in res.stderr
    assert not old.exists(), "oldest non-active session dir should be reaped for soft cap"
    assert newer.exists() and active.exists(), "newer + active session dirs stay"
    assert quarantine.exists() and (quarantine / "keep.txt").read_text() == "keep-me"
    assert (fx.ws / ".sabo" / "state.db").exists()


def test_storage_hard_cap_refuses_spawn_with_evidence_then_unblocks_after_shrink(tmp_path):
    """R5b: >=100% hard cap keeps tasks queued with storage-ceiling evidence,
    makes no spawn, and worker proceeds once the tree is manually shrunk."""
    fx = Fx(tmp_path)
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    tid = fx.enqueue("blocked by ceiling", no_review=True)
    big = fx.ws / ".sabo" / "big.bin"
    big.write_bytes(b"x" * 200000)
    mod = load_sabo_module()
    total = mod._tree_bytes(fx.ws / ".sabo")
    max_bytes = max(1, total // 2)
    with (fx.ws / "sabo.toml").open("a") as fh:
        fh.write(f"\nstate_max_bytes = {max_bytes}\n")
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    res = fx.sabo("worker", "--once")
    assert "storage ceiling" in res.stderr
    assert fx.task_row(tid)["state"] == "queued"
    assert not fx.invocations()
    conn = fx.db()
    evs = [json.loads(r[0]) for r in conn.execute(
        "SELECT evidence_json FROM runs WHERE task_id = ? ORDER BY id", (int(tid),))]
    conn.close()
    assert any("storage ceiling" in (ev.get("error") or "") or ev.get("storage_ceiling") for ev in evs)
    big.unlink()  # manual shrink
    fx.sabo("worker", "--once")
    assert fx.task_row(tid)["state"] == "done"
    assert build_invocations(fx) and build_invocations(fx)[0]["agent"] == "build"


def test_truncated_review_sets_diff_truncated_in_evidence_and_pr_body(fx):
    """R4 (GLM §2 recorded): a review diff cut at 61440 bytes sets
    diff_truncated in the review evidence and in the PR body."""
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work)
    fx.plan([
        {"expect": "build", "files": {"hello.txt": "good", "big.txt": "x" * 70000 + "\n"}},
        {"expect": "review", "verdict": "approved"},
    ])
    tid = fx.enqueue("big diff")
    fx.worker()
    assert fx.task_row(tid)["state"] == "done"
    conn = fx.db()
    evs = [json.loads(r[0]) for r in conn.execute(
        "SELECT evidence_json FROM runs WHERE task_id = ? AND lane = 'review' ORDER BY id", (tid,))]
    conn.close()
    assert evs and any(ev.get("diff_truncated") is True for ev in evs)
    gh_bodies = [" ".join(inv["argv"]) for inv in fx.gh_invocations() if inv["argv"][:2] == ["pr", "create"]]
    assert gh_bodies and all("diff_truncated=true" in b for b in gh_bodies)
    reviews = review_invocations(fx)
    assert reviews and "[diff truncated at 61440 bytes]" in reviews[0]["prompt"]
