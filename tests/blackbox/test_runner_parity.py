"""Black-box parity suite for scripts/sabo.py (v1 step 9a).

Drives the real CLI against throwaway repos + local bare remotes. The
opencode/gh/gitleaks binaries are stubs pointed to by sabo.toml keys only
(opencode_bin / gh_bin / gitleaks_bin - no env seams, F23). The opencode
stub consumes a scripted plan (stub-plan.json beside the stub): each step
may write files, commit, choose rc/stderr, or (review steps) emit a
SABO_RESULT verdict. Every invocation is logged to invocations.jsonl.
"""

import json
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
SABO = ROOT / "scripts" / "sabo.py"

OPENCODE_STUB = r'''
import json, os, subprocess, sys
from pathlib import Path
here = Path(__file__).resolve().parent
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
with open(here / "invocations.jsonl", "a") as fh:
    fh.write(json.dumps({"argv": argv, "session": session, "model": model,
                         "agent": agent, "cwd": os.getcwd(), "prompt": prompt[:300]}) + "\n")
plan_file = here / "stub-plan.json"
plan = json.loads(plan_file.read_text()) if plan_file.exists() else []
step = plan.pop(0) if plan else {}
plan_file.write_text(json.dumps(plan))
kind = "review" if agent == "plan" else "build"
if step.get("expect") and step["expect"] != kind:
    print(f"stub plan mismatch: want {step['expect']} got {kind}", file=sys.stderr)
    sys.exit(9)
for rel, content in step.get("files", {}).items():
    p = Path(rel)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(content)
if step.get("commits"):
    subprocess.run(["git", "add", "-A"], check=True)
    subprocess.run(["git", "-c", "user.name=stub", "-c", "user.email=stub@localhost",
                    "commit", "-q", "-m", "stub commit"], check=True)
if kind == "review":
    print(step.get("stdout", "Must: nothing\n").rstrip("\n"))
    print(f"SABO_RESULT status={step.get('verdict', 'approved')}")
else:
    print(step.get("stdout", "stub build done"))
if step.get("stderr"):
    print(step["stderr"], file=sys.stderr)
sys.exit(int(step.get("rc", 0)))
'''

GH_STUB = r'''
import json, sys
from pathlib import Path
here = Path(__file__).resolve().parent
with open(here / "invocations-gh.jsonl", "a") as fh:
    fh.write(json.dumps({"argv": sys.argv[1:]}) + "\n")
plan = {}
pf = here / "gh-plan.json"
if pf.exists():
    plan = json.loads(pf.read_text())
if plan.get("rc"):
    print("gh: create failed", file=sys.stderr)
    sys.exit(int(plan["rc"]))
print("https://example.invalid/pull/42")
'''


def git(cwd, *args):
    res = subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, text=True)
    assert res.returncode == 0, f"git {' '.join(args)}: {res.stderr}"
    return res.stdout.strip()


def write_exe(path, body):
    path.write_text("#!/usr/bin/env python3\n" + body)
    path.chmod(0o755)


class Fx:
    def __init__(self, tmp_path, gitleaks_rc=0, build_fallback=""):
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
            f'poll_seconds = 1\nrun_timeout_seconds = 60\nverify_timeout_seconds = 60\n'
            f'notify_url = ""\n')

    def make_repo(self, origin=True):
        work = self.tmp / "app"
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
            bare = self.tmp / "app.git"
            subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(bare)], check=True)
            git(work, "remote", "add", "origin", str(bare))
            git(work, "push", "-q", "origin", "main")
        return work, bare

    def sabo(self, *args, expect=0):
        res = subprocess.run([sys.executable, str(SABO), *args], cwd=str(self.ws),
                             capture_output=True, text=True, timeout=180)
        if expect is not None:
            assert res.returncode == expect, f"sabo {args}: rc={res.returncode}\n{res.stdout}\n{res.stderr}"
        return res

    def add_repo(self, work, verify="python3 verify.py"):
        args = ["add", str(work)]
        if verify is not None:
            args += ["--verify", verify]
        self.sabo(*args)

    def enqueue(self, task="do the thing", no_review=False):
        args = ["run", "app", task]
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
    work, _bare = fx.make_repo(origin=True)
    fx.add_repo(work, verify=None)  # no package.json/Makefile -> detect empty
    fx.plan([{"expect": "build", "files": {"hello.txt": "good"}}])
    tid = fx.enqueue("no verify repo")
    fx.worker()
    row = fx.task_row(tid)
    assert row["state"] == "unverified"
    assert "verify=none" in fx.status(tid)
    assert row["pushed_sha"] == "" and row["pr_url"] == ""
    # nothing committed: ticket branch sits at the base tip
    assert git(work, "rev-parse", f"opencode/{tid}") == git(work, "rev-parse", "main")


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
