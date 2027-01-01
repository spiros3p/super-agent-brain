#!/usr/bin/env python3
"""sabo - Python+SQLite runner (v1 step 9a).

Stdlib only. CLI: add / run / status / log / retry / worker.
Mirrors the Bash steps 2/3/7 semantics (branch attach order, C2 agent-commit
rescue, verify gate with same-session repairs, C4 review-repair loop, E4
provider fallback, PF5 local-only repos, guarded scan/commit/push, PR create)
behind one SQLite state file and one sabo.toml. Bash runners stay untouched
this dispatch; wave-3 deletion follows after black-box parity.

Config (sabo.toml, read with tomllib, written minimally by hand):
  state_db (top level, default ".sabo/state.db" relative to the config dir)
  [[repos]] name / path / verify
  [lanes] build / review / plan / build_fallback models, opencode_bin,
          gh_bin, gitleaks_bin passthrough keys
  [worker] poll_seconds (5), run_timeout_seconds (3600),
           verify_timeout_seconds (900), notify_url (optional webhook)
No env-var seams on production paths (F23): binaries/state are toml keys
only; defaults are the real binaries. Testability goes through the toml.

States: queued -> running -> verifying -> reviewing -> pushing -> done.
Terminal side states: failed, unverified (no verify cmd; never done),
pushed_no_pr (pushed + verified + reviewed, but PR creation failed; NOT
done - retry resumes it), interrupted (worker died mid-task; marked at
worker startup, never auto-resumed blindly - retry re-queues it).
Local-only repos (no origin) end `done` with pushed=<local sha>, pr=- and
local_only=1 in run evidence (PF5); that is the only done-without-PR path.
Result line per finished task:
  verify=pass|fail|none review=approved|rejected|skipped pushed=<sha> pr=<url>
"""

import fcntl
import hashlib
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import tomllib
import urllib.request
import uuid
from pathlib import Path

ACTIVE_STATES = ("running", "verifying", "reviewing", "pushing")
RETRYABLE_STATES = ("failed", "unverified", "interrupted", "pushed_no_pr", "done")
PROVIDER_RE = re.compile(
    r"provider[\s\W]{0,4}(error|unavailable|failed|failure)|rate[ _-]?limit|overloaded"
    r"|too many requests|(http|status|code)[^0-9]{0,4}(429|502|503|529)([^0-9]|$)"
    r"|connection (reset|refused|timed out|closed|error)|service unavailable"
    r"|temporarily unavailable|upstream (error|unavailable)|network (error|unreachable)"
    r"|api connection|timed out",
    re.IGNORECASE,
)
SECRET_PATH_RE = re.compile(r"(^|/)(\.env(\..*)?|[^/]+\.pem|[^/]+\.key|id_rsa.*)$")
JUNK_SEGMENTS = ("node_modules", "__pycache__", ".DS_Store")
DIFF_CAP_BYTES = 61440
SCHEMA = """
CREATE TABLE IF NOT EXISTS tasks (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  repo TEXT NOT NULL, repo_path TEXT NOT NULL, task TEXT NOT NULL,
  branch TEXT NOT NULL, session_id TEXT NOT NULL, state TEXT NOT NULL,
  verify TEXT NOT NULL DEFAULT '', review TEXT NOT NULL DEFAULT '',
  pushed_sha TEXT NOT NULL DEFAULT '', pr_url TEXT NOT NULL DEFAULT '',
  no_review INTEGER NOT NULL DEFAULT 0, pid INTEGER,
  created TEXT NOT NULL, updated TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS runs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  task_id INTEGER NOT NULL, lane TEXT NOT NULL, started_at TEXT NOT NULL,
  ended_at TEXT, rc INTEGER, evidence_json TEXT NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS idx_tasks_state ON tasks(state);
"""


class Fail(Exception):
    """Task-level failure: terminal state gets a named reason in evidence."""


def now_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def toml_str(value):
    return json.dumps(str(value), ensure_ascii=False)


def write_toml(path, cfg):
    lines = []
    if cfg.get("state_db"):
        lines.append(f"state_db = {toml_str(cfg['state_db'])}")
    for repo in cfg.get("repos", []):
        lines += ["", "[[repos]]", f"name = {toml_str(repo.get('name', ''))}",
                  f"path = {toml_str(repo.get('path', ''))}",
                  f"verify = {toml_str(repo.get('verify', ''))}"]
    lanes = cfg.get("lanes", {})
    lines += ["", "[lanes]"]
    for key in ("build", "review", "plan", "build_fallback", "opencode_bin", "gh_bin", "gitleaks_bin"):
        lines.append(f"{key} = {toml_str(lanes.get(key, ''))}")
    worker = cfg.get("worker", {})
    lines += ["", "[worker]"]
    for key in ("poll_seconds", "run_timeout_seconds", "verify_timeout_seconds"):
        lines.append(f"{key} = {int(worker.get(key, 0))}")
    lines.append(f"notify_url = {toml_str(worker.get('notify_url', ''))}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def load_config(path):
    cfg = {"repos": [], "state_db": ".sabo/state.db",
           "lanes": {"build": "", "review": "", "plan": "", "build_fallback": "",
                     "opencode_bin": "opencode", "gh_bin": "gh", "gitleaks_bin": "gitleaks"},
           "worker": {"poll_seconds": 5, "run_timeout_seconds": 3600,
                      "verify_timeout_seconds": 900, "notify_url": ""}}
    if path.exists():
        with path.open("rb") as fh:
            raw = tomllib.load(fh)
        for key in ("state_db", "opencode_bin", "gh_bin", "gitleaks_bin"):
            if isinstance(raw.get(key), str) and raw[key]:
                cfg[key] = raw[key]
        for key in raw.get("lanes", {}):
            if isinstance(raw["lanes"][key], str):
                cfg["lanes"][key] = raw["lanes"][key]
        for key in ("poll_seconds", "run_timeout_seconds", "verify_timeout_seconds", "notify_url"):
            if key in raw.get("worker", {}):
                cfg["worker"][key] = raw["worker"][key]
        cfg["repos"] = [r for r in raw.get("repos", []) if isinstance(r, dict)]
    # Neutralize empty passthrough keys back to real binary defaults.
    defaults = {"opencode_bin": "opencode", "gh_bin": "gh", "gitleaks_bin": "gitleaks"}
    for key in defaults:
        val = cfg["lanes"].get(key) or cfg.get(key) or ""
        cfg["lanes"][key] = val if isinstance(val, str) and val else defaults[key]
    return cfg


def state_db_path(cfg, config_path):
    raw = cfg.get("state_db") or ".sabo/state.db"
    p = Path(raw)
    return p if p.is_absolute() else config_path.resolve().parent / p


def connect(db_path):
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path), timeout=30)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA busy_timeout=30000")
    conn.executescript(SCHEMA)
    conn.commit()
    return conn


def cas(conn, task_id, expected, new_state, **fields):
    allowed = {"verify", "review", "pushed_sha", "pr_url", "pid", "repo_path", "task"}
    sets = ["state = ?", "updated = ?"]
    vals = [new_state, now_iso()]
    for key, val in fields.items():
        if key not in allowed:
            raise ValueError(f"cas field not allowed: {key}")
        sets.append(f"{key} = ?")
        vals.append(val)
    marks = ",".join("?" for _ in expected)
    cur = conn.execute(f"UPDATE tasks SET {', '.join(sets)} WHERE id = ? AND state IN ({marks})",
                       [*vals, task_id, *expected])
    conn.commit()
    return cur.rowcount == 1


def get_task(conn, task_id):
    return conn.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()


def journal_start(conn, task_id, lane, evidence):
    cur = conn.execute("INSERT INTO runs (task_id, lane, started_at, evidence_json) VALUES (?, ?, ?, ?)",
                       (task_id, lane, now_iso(), json.dumps(evidence)))
    conn.commit()
    return cur.lastrowid


def journal_end(conn, run_id, rc, evidence):
    conn.execute("UPDATE runs SET ended_at = ?, rc = ?, evidence_json = ? WHERE id = ?",
                 (now_iso(), rc, json.dumps(evidence), run_id))
    conn.commit()


def merge_evidence(conn, run_id, **extra):
    row = conn.execute("SELECT evidence_json FROM runs WHERE id = ?", (run_id,)).fetchone()
    ev = json.loads(row["evidence_json"]) if row else {}
    ev.update(extra)
    conn.execute("UPDATE runs SET evidence_json = ? WHERE id = ?", (json.dumps(ev), run_id))
    conn.commit()
    return ev


def run_cmd(argv, cwd=None, timeout=0, env=None, input_text=None):
    try:
        return subprocess.run(argv, cwd=str(cwd) if cwd else None, timeout=timeout or None,
                              env=env, input=input_text, capture_output=True, text=True)
    except subprocess.TimeoutExpired as exc:
        def _txt(v):
            return v.decode(errors="replace") if isinstance(v, bytes) else (v or "")
        class R:  # minimal CompletedProcess stand-in
            returncode = 124
            stdout = _txt(exc.stdout)
            stderr = _txt(exc.stderr)
        return R()
    except OSError as exc:
        class R:
            returncode = 127
            stdout = ""
            stderr = str(exc)
        return R()


def git(repo, *args, check=False):
    res = run_cmd(["git", "-C", str(repo), *args])
    if check and res.returncode != 0:
        raise Fail(f"git {' '.join(args)} failed rc={res.returncode}: {(res.stderr or '').strip()[:300]}")
    return res


def git_out(repo, *args):
    res = git(repo, *args)
    return res.stdout.strip() if res.returncode == 0 else ""


def has_ref(repo, ref):
    return git(repo, "rev-parse", "--verify", "--quiet", ref).returncode == 0


def is_ancestor(repo, anc, desc):
    return git(repo, "merge-base", "--is-ancestor", anc, desc).returncode == 0


def dirty_text(repo):
    res = git(repo, "status", "--porcelain")
    if res.returncode != 0:
        raise Fail(f"git status failed in {repo} rc={res.returncode}")
    return res.stdout


def canonical_repo_key(repo_path):
    """F16 identity: git-common-dir resolved (pwd -P semantics) per repo."""
    res = git(repo_path, "rev-parse", "--git-common-dir")
    if res.returncode == 0 and res.stdout.strip():
        common = Path(res.stdout.strip())
        if not common.is_absolute():
            common = Path(repo_path) / common
        return str(common.resolve())
    return str(Path(repo_path).resolve())


def repo_lock_path(state_dir, repo_path):
    digest = hashlib.sha1(canonical_repo_key(repo_path).encode()).hexdigest()
    return state_dir / "locks" / f"{digest}.lock"


def kill_tagged_leftovers(tag):
    """Kill child processes still tagged SABO_RUN_ID=<tag> (skip self/ancestors)."""
    if not tag or not Path("/proc").is_dir():
        return
    skip = set()
    pid = os.getpid()
    while pid and pid > 1 and pid not in skip:
        skip.add(pid)
        try:
            stat = Path(f"/proc/{pid}/stat").read_text()
            pid = int(stat[stat.rfind(")") + 2:].split()[1])
        except (OSError, ValueError, IndexError):
            break
    victims = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid in skip:
            continue
        try:
            env = (entry / "environ").read_bytes()
        except OSError:
            continue
        if f"SABO_RUN_ID={tag}".encode() in env.split(b"\0"):
            victims.append(pid)
    for pid in victims:
        try:
            os.kill(pid, 15)
        except OSError:
            pass
    deadline = time.time() + 2
    for pid in victims:
        while time.time() < deadline and Path(f"/proc/{pid}").exists():
            time.sleep(0.05)
        if Path(f"/proc/{pid}").exists():
            try:
                os.kill(pid, 9)
            except OSError:
                pass


def spawn_opencode(cfg, repo_path, model, agent, session_id, prompt, timeout):
    """opencode run --standalone --session-id <id> -m <model> <prompt>.

    stdout/stderr captured separately (provider classification reads stderr
    only). GH_TOKEN stripped from the model child; SABO_RUN_ID tags it.
    """
    argv = [cfg["lanes"]["opencode_bin"], "run", "--standalone"]
    if agent:
        argv += ["--agent", agent]
    if model:
        argv += ["-m", model]
    if session_id:
        argv += ["--session-id", session_id]
    argv.append(prompt)
    env = dict(os.environ)
    env.pop("GH_TOKEN", None)
    tag = uuid.uuid4().hex
    env["SABO_RUN_ID"] = tag
    try:
        proc = subprocess.Popen(argv, cwd=str(repo_path), env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, start_new_session=True)
    except OSError as exc:
        return 127, "", str(exc), tag
    try:
        out, err = proc.communicate(timeout=timeout or None)
        rc = proc.returncode
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, 15)
            out, err = proc.communicate(timeout=5)
        except Exception:
            try:
                os.killpg(proc.pid, 9)
            except OSError:
                pass
            out, err = proc.communicate()
        rc = 124
        err = (err or "") + "\n[sabo] spawn timeout\n"
    kill_tagged_leftovers(tag)
    return rc, out or "", err or "", tag


def provider_match(stderr_text):
    tail = "\n".join((stderr_text or "").splitlines()[-50:])
    return bool(PROVIDER_RE.search(tail))


def resolve_gitleaks(cfg):
    val = cfg["lanes"].get("gitleaks_bin") or "gitleaks"
    if "/" in val:
        return val if Path(val).exists() else None
    return shutil.which(val)


def scan_diff_text(cfg, diff_text, label):
    """Both scanners over a diff: brief-secrets (if sibling script exists)
    on added lines, then REQUIRED gitleaks (fail-closed when absent)."""
    added = "\n".join(l[1:] for l in diff_text.splitlines() if l.startswith("+") and not l.startswith("+++"))
    checker = Path(__file__).resolve().parent / "check-brief-secrets.sh"
    if checker.exists():
        res = run_cmd(["bash", str(checker)], input_text=added)
        if res.returncode != 0:
            raise Fail(f"credential scan blocked ({label}): check-brief-secrets rc={res.returncode} "
                       f"{(res.stderr or '').strip()[:200]}")
    gl = resolve_gitleaks(cfg)
    if not gl:
        raise Fail(f"credential scan blocked ({label}): gitleaks not on PATH; scanner required "
                   "(install pinned gitleaks or set lanes.gitleaks_bin in sabo.toml)")
    with tempfile.TemporaryDirectory(prefix="sabo-scan-") as td:
        patch = Path(td) / "diff.patch"
        patch.write_text(diff_text, encoding="utf-8", errors="replace")
        res = run_cmd([gl, "detect", "--source", str(patch), "--no-git"])
    if res.returncode != 0:
        raise Fail(f"credential scan blocked ({label}): gitleaks rc={res.returncode} "
                   f"{(res.stderr or res.stdout or '').strip()[:300]}")


def check_staged_paths(repo):
    res = git(repo, "diff", "--cached", "--name-status", "-z")
    if res.returncode != 0:
        raise Fail("git diff --cached --name-status failed")
    parts = res.stdout.split("\0")
    idx = 0
    while idx < len(parts):
        status = parts[idx]
        idx += 1
        if not status:
            continue
        path = parts[idx] if idx < len(parts) else ""
        idx += 1
        if status.startswith(("C", "R")):
            idx += 1  # destination already consumed as path; skip next source/dest pair member
            path = parts[idx - 1] if idx - 1 < len(parts) else path
        if SECRET_PATH_RE.search(path):
            raise Fail(f"credential-blocked path refused: {path}")
        if status.startswith("A") and any(seg in JUNK_SEGMENTS for seg in path.split("/")):
            raise Fail(f"junk path refused: {path}")


def commit_local(cfg, repo, branch, ticket, message, base_sha):
    """Guarded stage/scan/commit (no push). Returns HEAD sha."""
    git(repo, "add", "-A", check=True)
    check_staged_paths(repo)
    staged = git(repo, "diff", "--cached").stdout
    if staged.strip():
        scan_diff_text(cfg, staged, "staged diff")
        env = dict(os.environ)
        res = run_cmd(["git", "-C", str(repo), "-c", "user.name=sabo", "-c",
                       "user.email=sabo@localhost", "commit", "-q", "-m", message], env=env)
        if res.returncode != 0:
            raise Fail(f"git commit failed rc={res.returncode}: {(res.stderr or '').strip()[:300]}")
    head = git_out(repo, "rev-parse", "HEAD")
    if head == base_sha:
        raise Fail(f"empty patch: no changes on {branch} for ticket {ticket}")
    return head


def c2_precheck(repo, branch, pre_head):
    """Agent-committed work on the ticket branch: reset --soft to pre-spawn
    HEAD so the normal scan/commit path owns it. Stranded/diverged fails."""
    cur_branch = git_out(repo, "branch", "--show-current")
    cur_head = git_out(repo, "rev-parse", "HEAD")
    if not pre_head or not cur_head or cur_head == pre_head:
        return
    if cur_branch != branch:
        raise Fail(f"work stranded: HEAD {cur_head} on '{cur_branch}' != pre-spawn {pre_head} on {branch}")
    if not is_ancestor(repo, pre_head, cur_head):
        raise Fail(f"HEAD {cur_head} is not descended from pre-spawn {pre_head} (rewritten history)")
    git(repo, "reset", "--soft", pre_head, check=True)


def attach_branch(repo, branch):
    """local -> origin -> base order; divergence stops pre-spawn.
    Returns (base_name, base_sha, pre_head, has_origin)."""
    has_origin = git(repo, "remote", "get-url", "origin").returncode == 0
    recorded = git_out(repo, "config", "--get", f"branch.{branch}.opencodeBase")
    if has_origin:
        git(repo, "remote", "set-head", "origin", "--auto")
        res = git(repo, "fetch", "--prune", "origin")
        if res.returncode != 0:
            raise Fail(f"fetch failed in {repo}; sync before dispatch")
        head_ref = git_out(repo, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")
        if head_ref:
            base_name = head_ref.removeprefix("refs/remotes/origin/")
        elif has_ref(repo, "refs/remotes/origin/dev"):
            base_name = "dev"
        else:
            base_name = "main"
        base_ref = f"refs/remotes/origin/{base_name}"
        if not has_ref(repo, base_ref):
            raise Fail(f"base branch {base_ref} does not exist (origin/HEAD={head_ref or 'unknown'})")
    else:
        base_name = ""
        if recorded and has_ref(repo, f"refs/heads/{recorded}"):
            base_name = recorded
        else:
            for cand in ("dev", "main", "master"):
                if has_ref(repo, f"refs/heads/{cand}"):
                    base_name = cand
                    break
        if not base_name:
            cur = git_out(repo, "branch", "--show-current")
            base_name = cur if cur and not cur.startswith("opencode/") else "main"
        base_ref = f"refs/heads/{base_name}"
        if not has_ref(repo, base_ref):
            raise Fail(f"local-only repo (no origin): base branch {base_name} does not exist")
    if recorded and has_origin and recorded != base_name:
        raise Fail(f"recorded base {recorded} differs from current base {base_name} on {branch}; "
                   "merge the base into the branch and rerun (owner authorizes resume)")
    if dirty_text(repo).strip():
        raise Fail(f"dirty tree in {repo}; refusing dispatch on a dirty checkout")
    local_sha = git_out(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}^{{commit}}")
    origin_sha = ""
    if has_origin:
        origin_sha = git_out(repo, "rev-parse", "--verify", "--quiet", f"refs/remotes/origin/{branch}^{{commit}}")
    if local_sha and origin_sha and local_sha != origin_sha:
        if is_ancestor(repo, local_sha, origin_sha):
            git(repo, "checkout", "-q", branch, check=True)
            git(repo, "merge", "--ff-only", f"refs/remotes/origin/{branch}", check=True)
        elif is_ancestor(repo, origin_sha, local_sha):
            git(repo, "checkout", "-q", branch, check=True)
        else:
            raise Fail(f"diverged: local {branch} {local_sha} and origin {origin_sha} diverged; stopping pre-spawn")
    elif local_sha:
        git(repo, "checkout", "-q", branch, check=True)
    elif origin_sha:
        git(repo, "checkout", "-q", "-b", branch, f"refs/remotes/origin/{branch}", check=True)
    else:
        git(repo, "checkout", "-q", "-b", branch, base_ref, check=True)
    if not recorded:
        git(repo, "config", f"branch.{branch}.opencodeBase", base_name)
    base_sha = git_out(repo, "rev-parse", base_ref)
    pre_head = git_out(repo, "rev-parse", "HEAD")
    return base_name, base_sha, pre_head, has_origin


def remote_branch_sha(repo, branch):
    res = git(repo, "ls-remote", "origin", f"refs/heads/{branch}")
    if res.returncode != 0 or not res.stdout.strip():
        return ""
    return res.stdout.split()[0]


def notify(cfg, task_row, state):
    url = cfg["worker"].get("notify_url") or ""
    if not url:
        return
    payload = json.dumps({"task": task_row["id"], "repo": task_row["repo"], "state": state,
                          "verify": task_row["verify"], "review": task_row["review"],
                          "pushed": task_row["pushed_sha"], "pr": task_row["pr_url"]}).encode()
    try:
        req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
        urllib.request.urlopen(req, timeout=5).close()
    except Exception:
        pass  # fire-and-forget: notify failure never changes task state


def gc_sessions(state_dir):
    """Session GC: delete per-session dirs under <state>/sessions older
    than 7 days by newest-entry mtime. Best-effort, startup only."""
    root = state_dir / "sessions"
    if not root.is_dir():
        return
    cutoff = time.time() - 7 * 86400
    for child in root.iterdir():
        if not child.is_dir():
            continue
        try:
            newest = child.stat().st_mtime
            for p in child.rglob("*"):
                newest = max(newest, p.stat().st_mtime)
        except OSError:
            continue
        if newest < cutoff:
            shutil.rmtree(child, ignore_errors=True)


def recover_interrupted(conn):
    """F18: tasks stuck in an active state with a dead/absent pid (or this
    process's pid, which cannot be a live prior worker) -> interrupted.
    Never auto-resumed; completed tasks are untouched."""
    marks = ",".join("?" for _ in ACTIVE_STATES)
    rows = conn.execute(f"SELECT id, pid FROM tasks WHERE state IN ({marks})", ACTIVE_STATES).fetchall()
    for row in rows:
        pid = row["pid"]
        alive = False
        if pid and pid != os.getpid():
            try:
                os.kill(pid, 0)
                alive = True
            except PermissionError:
                alive = True
            except OSError:
                alive = False
        if alive:
            continue
        if cas(conn, row["id"], ACTIVE_STATES, "interrupted", pid=None):
            open_runs = conn.execute(
                "SELECT id, evidence_json FROM runs WHERE task_id = ? AND ended_at IS NULL", (row["id"],)).fetchall()
            for run in open_runs:
                ev = json.loads(run["evidence_json"] or "{}")
                ev["interrupted"] = True
                conn.execute("UPDATE runs SET ended_at = ?, rc = -1, evidence_json = ? WHERE id = ?",
                             (now_iso(), json.dumps(ev), run["id"]))
            conn.commit()


class Executor:
    def __init__(self, cfg, config_path, conn, task):
        self.cfg = cfg
        self.conn = conn
        self.task = dict(task)
        self.repo = Path(task["repo_path"])
        self.branch = task["branch"]
        self.ticket = str(task["id"])
        self.session_id = task["session_id"]
        self.state_dir = state_db_path(cfg, config_path).parent
        self.run_timeout = int(cfg["worker"].get("run_timeout_seconds") or 0)
        self.verify_timeout = int(cfg["worker"].get("verify_timeout_seconds") or 900)
        self.evidence_extra = {}

    # -- spawn helpers -------------------------------------------------
    def spawn(self, lane_label, model, agent, prompt):
        run_id = journal_start(self.conn, self.task["id"], lane_label,
                               {"prompt": prompt[:2000], "session_id": self.session_id,
                                "model": model, "agent": agent})
        rc, out, err, tag = spawn_opencode(self.cfg, self.repo, model, agent,
                                           self.session_id, prompt, self.run_timeout)
        journal_end(self.conn, run_id, rc, {"prompt": prompt[:2000], "session_id": self.session_id,
                                            "model": model, "agent": agent, "stdout": out,
                                            "stderr": err, "run_tag": tag})
        return rc, out, err, run_id

    def spawn_build(self, model, prompt, lane_label="build"):
        return self.spawn(lane_label, model, "build", prompt)

    # -- verify gate ---------------------------------------------------
    def run_verify(self, verify_cmd, pre_head):
        """Returns pass|fail|none. Fail -> same-session repair, max 2 turns."""
        if not verify_cmd:
            return "none"
        turns = 0
        while True:
            run_id = journal_start(self.conn, self.task["id"], "verify",
                                   {"cmd": verify_cmd, "turn": turns})
            res = run_cmd(["bash", "-c", verify_cmd], cwd=self.repo, timeout=self.verify_timeout)
            journal_end(self.conn, run_id, res.returncode,
                        {"cmd": verify_cmd, "turn": turns, "stdout": res.stdout, "stderr": res.stderr})
            if res.returncode == 0:
                return "pass"
            if turns >= 2:
                return "fail"
            c2_precheck(self.repo, self.branch, pre_head)
            tail = "\n".join((res.stdout + res.stderr).splitlines()[-100:])
            turns += 1
            prompt = (f"[repair turn {turns} for ticket {self.ticket}] The repo verify command failed. "
                      f"Fix the failures and stop. Original task context is earlier in this session.\n"
                      f"Verify failure tail (last 100 lines):\n{tail}")
            rc, _out, _err, _rid = self.spawn_build(self.cfg["lanes"].get("build", ""), prompt)
            if rc != 0:
                return "fail"
            c2_precheck(self.repo, self.branch, pre_head)

    # -- review ----------------------------------------------------------
    def review_once(self, base_sha, rebelow):
        head_before = git_out(self.repo, "rev-parse", "HEAD")
        diff = git(self.repo, "diff", f"{base_sha}..{head_before}").stdout if head_before else ""
        files = git(self.repo, "diff", "--name-only", f"{base_sha}..{head_before}").stdout if head_before else ""
        trunc = ""
        if len(diff.encode(errors="replace")) > DIFF_CAP_BYTES:
            diff = diff.encode(errors="replace")[:DIFF_CAP_BYTES].decode(errors="replace")
            trunc = "\n[diff truncated at 61440 bytes]\n"
        prompt = (f"Review ticket {self.ticket} on branch {self.branch} at head {head_before}.\n"
                  f"Scope: {self.task['repo']}\nChanged files:\n{files}{trunc}\nDiff:\n{diff}\n"
                  f"{rebelow}End with exactly one verdict line as the last non-empty line:\n"
                  "SABO_RESULT status=approved\nor\nSABO_RESULT status=rejected")
        rc, out, _err, run_id = self.spawn("review", self.cfg["lanes"].get("review", ""), "plan", prompt)
        verdict = None
        for line in out.splitlines():
            s = line.strip()
            if s == "SABO_RESULT status=approved":
                verdict = "approved"
            elif s == "SABO_RESULT status=rejected":
                verdict = "rejected"
            elif s.startswith("SABO_RESULT status="):
                verdict = "unverified"
        head_after = git_out(self.repo, "rev-parse", "HEAD")
        if rc != 0 or head_after != head_before or verdict is None:
            verdict = "unverified"
        merge_evidence(self.conn, run_id, verdict=verdict, bound_head=head_before)
        findings = "\n".join(l for l in out.splitlines() if not l.strip().startswith("SABO_"))
        return verdict, findings[-4000:]

    # -- provider fallback ----------------------------------------------
    def try_provider_fallback(self, rc, stderr, pre_head):
        """E4 once: provider signature on stderr + nonzero + no commits ->
        stash partial work, apply it back guarded, spawn fallback model."""
        model_fb = self.cfg["lanes"].get("build_fallback", "")
        if not model_fb or rc == 0 or not provider_match(stderr):
            return None
        if git_out(self.repo, "rev-parse", "HEAD") != pre_head:
            return None  # agent commits produced: business outcome, never fallback
        stash_ref = ""
        if dirty_text(self.repo).strip():
            res = git(self.repo, "stash", "push", "--include-untracked", "-m", f"sabo fallback ticket={self.ticket}")
            if res.returncode != 0:
                raise Fail(f"provider-fallback stash failed for {self.ticket}; partial work preserved dirty")
            stash_ref = git_out(self.repo, "rev-parse", f"stash@{{0}}")
            git(self.repo, "checkout", "-q", self.branch)
            res = git(self.repo, "stash", "apply", stash_ref)
            if res.returncode != 0:
                raise Fail(f"provider-fallback stash apply failed for {self.ticket}; stash {stash_ref} preserved")
            git(self.repo, "stash", "drop", stash_ref)
        rc2, out2, err2, fb_run = self.spawn_build(model_fb,
                                                   f"Provider-fallback retry for ticket {self.ticket} "
                                                   "(original build failed with a provider/transport signature; "
                                                   "partial work preserved on this branch). Original task is in "
                                                   f"this session context.\n{self.task['task']}",
                                                   lane_label="build-fallback")
        merge_evidence(self.conn, fb_run, fallback_model=model_fb, stash=stash_ref or "none",
                       signature="provider-transport")
        if rc2 != 0:
            raise Fail(f"provider fallback failed rc={rc2} for {self.ticket}")
        return rc2, out2, err2

    # -- main pipeline -----------------------------------------------------
    def execute(self):
        tid = self.task["id"]
        if not cas(self.conn, tid, {"queued"}, "running", pid=os.getpid()):
            return
        session_dir = self.state_dir / "sessions" / self.session_id
        session_dir.mkdir(parents=True, exist_ok=True)
        (session_dir / "session-created").touch(exist_ok=True)
        base_name, base_sha, pre_head, has_origin = attach_branch(self.repo, self.branch)
        self.task["base"] = base_name
        verify_cmd = self.task.get("verify_cmd") or ""
        cas(self.conn, tid, {"running"}, "verifying")
        rc, out, err, _rid = self.spawn_build(self.cfg["lanes"].get("build", ""), self.task["task"])
        if rc != 0:
            fb = self.try_provider_fallback(rc, err, pre_head)
            if fb is None:
                raise Fail(f"build spawn failed rc={rc} for ticket {self.ticket}")
            rc, out, err = fb
        c2_precheck(self.repo, self.branch, pre_head)
        verdict_v = self.run_verify(verify_cmd, pre_head)
        if verdict_v == "none":
            cas(self.conn, tid, {"verifying", "running"}, "unverified", verify="none")
            self.finish_notify("unverified")
            return
        if verdict_v == "fail":
            cas(self.conn, tid, {"verifying", "running"}, "failed", verify="fail")
            self.finish_notify("failed")
            return
        no_review = bool(self.task.get("no_review"))
        cas(self.conn, tid, {"verifying", "running"}, "reviewing", verify="pass")
        message = f"sabo({self.ticket}): {self.task['task'].splitlines()[0][:72]}"
        head = commit_local(self.cfg, self.repo, self.branch, self.ticket, message, base_sha)
        review_state = "skipped"
        if not no_review:
            rounds = 0
            while True:
                verdict, findings = self.review_once(base_sha, "")
                rounds += 1
                if verdict == "approved":
                    review_state = "approved"
                    break
                if verdict == "unverified":
                    cas(self.conn, tid, {"reviewing"}, "failed", review="unverified")
                    self.finish_notify("failed")
                    return
                if rounds > 2:  # initial + max 2 repair rounds
                    cas(self.conn, tid, {"reviewing"}, "failed", review="rejected")
                    self.finish_notify("failed")
                    return
                rc_r, _o, _e, _r = self.spawn_build(
                    self.cfg["lanes"].get("build", ""),
                    f"Review repair round {rounds} for ticket {self.ticket}. Address every finding below, "
                    f"then stop.\n\nFindings:\n{findings}\n\nOriginal task context is earlier in this session.")
                if rc_r != 0:
                    raise Fail(f"review repair build failed rc={rc_r} for {self.ticket}")
                c2_precheck(self.repo, self.branch, pre_head)
                if self.run_verify(verify_cmd, pre_head) != "pass":
                    cas(self.conn, tid, {"reviewing"}, "failed", verify="fail")
                    self.finish_notify("failed")
                    return
                head = commit_local(self.cfg, self.repo, self.branch, self.ticket, message, base_sha)
        cas(self.conn, tid, {"reviewing", "verifying"}, "pushing", review=review_state)
        self.push_and_pr(base_name, base_sha, has_origin, head, review_state)

    def push_and_pr(self, base_name, base_sha, has_origin, head, review_state):
        tid = self.task["id"]
        if has_origin:
            rng = git(self.repo, "diff", f"{base_sha}..{head}").stdout
            scan_diff_text(self.cfg, rng, "push range")
            res = git(self.repo, "push", "origin", self.branch)
            if res.returncode != 0:
                raise Fail(f"push failed for {self.ticket}: {(res.stderr or '').strip()[:300]}")
            remote = remote_branch_sha(self.repo, self.branch)
            if remote != head:
                raise Fail(f"push guarantee violated: remote {remote or 'unknown'} != local {head}")
            cas(self.conn, tid, {"pushing"}, "pushing", pushed_sha=head)
            gh = self.cfg["lanes"].get("gh_bin") or "gh"
            res = run_cmd([gh, "pr", "create", "--head", self.branch, "--base", base_name,
                           "--title", f"sabo({self.ticket}): {self.task['task'].splitlines()[0][:72]}",
                           "--body", f"sabo task {self.ticket} verify=pass review={review_state} pushed={head}"],
                          cwd=self.repo)
            url = ""
            for line in (res.stdout or "").splitlines():
                if line.strip().startswith("http"):
                    url = line.strip()
            if res.returncode != 0 or not url:
                cas(self.conn, tid, {"pushing"}, "pushed_no_pr", pushed_sha=head, pr_url="")
                merge_evidence(self.conn, self.last_run_id(), local_only=0, pushed_no_pr=1)
                self.finish_notify("pushed_no_pr")
                return
            cas(self.conn, tid, {"pushing"}, "done", pushed_sha=head, pr_url=url)
            self.finish_notify("done")
        else:
            cas(self.conn, tid, {"pushing"}, "done", pushed_sha=head, pr_url="")
            merge_evidence(self.conn, self.last_run_id(), local_only=1)
            self.finish_notify("done")

    def last_run_id(self):
        row = self.conn.execute("SELECT MAX(id) AS m FROM runs WHERE task_id = ?", (self.task["id"],)).fetchone()
        return row["m"] if row and row["m"] else 0

    def finish_notify(self, state):
        row = get_task(self.conn, self.task["id"])
        if row:
            notify(self.cfg, row, state)
        print(f"task {self.task['id']} state={state} verify={row['verify'] if row else ''} "
              f"review={row['review'] if row else ''} pushed={row['pushed_sha'] if row else ''} "
              f"pr={row['pr_url'] if row else ''}", flush=True)

    def fail(self, reason):
        tid = self.task["id"]
        cas(self.conn, tid, ACTIVE_STATES, "failed")
        run_id = journal_start(self.conn, tid, "build", {"error": reason})
        journal_end(self.conn, run_id, 1, {"error": reason})
        self.finish_notify("failed")


def execute_task(cfg, config_path, db_path, task_id):
    conn = connect(db_path)
    try:
        row = get_task(conn, task_id)
        if not row or row["state"] != "queued":
            return
        verify_cmd = ""
        for repo in cfg.get("repos", []):
            if repo.get("name") == row["repo"]:
                verify_cmd = repo.get("verify", "") or ""
                break
        task = dict(row)
        task["no_review"] = bool(row["no_review"])
        task["verify_cmd"] = verify_cmd
        # verify cmd comes from the repo row in sabo.toml at execution time:
        # task row only implicitly via repos; re-reading at execution keeps
        # `sabo add --verify` edits effective. tasks.verify column holds
        # pass/fail/none outcome, never the command.
        ex = Executor(cfg, config_path, conn, task)
        try:
            ex.execute()
        except Fail as exc:
            ex.fail(str(exc))
        except Exception as exc:  # never thread-die silently
            ex.fail(f"internal: {exc!r}")
    finally:
        conn.close()


# --------------------------------------------------------------------------
# CLI commands
# --------------------------------------------------------------------------

def find_repo(cfg, name):
    for repo in cfg.get("repos", []):
        if repo.get("name") == name or repo.get("path") == name:
            return repo
    return None


def detect_verify(repo_path):
    pkg = Path(repo_path) / "package.json"
    if pkg.exists():
        try:
            scripts = json.loads(pkg.read_text(encoding="utf-8")).get("scripts", {})
        except (ValueError, OSError):
            scripts = {}
        if scripts.get("verify"):
            return "npm run verify"
        if scripts.get("test"):
            return "npm test"
    mk = Path(repo_path) / "Makefile"
    if mk.exists():
        text = mk.read_text(encoding="utf-8", errors="replace")
        for target in ("verify", "test"):
            if re.search(rf"^{target}\s*:", text, re.MULTILINE):
                return f"make {target}"
    return ""


def cmd_add(cfg, config_path, args):
    verify = None
    name_override = None
    positional = []
    i = 0
    while i < len(args):
        if args[i] == "--verify" and i + 1 < len(args):
            verify = args[i + 1]
            i += 2
        elif args[i] == "--name" and i + 1 < len(args):
            name_override = args[i + 1]
            i += 2
        else:
            positional.append(args[i])
            i += 1
    if not positional:
        print("sabo add: <git-url-or-path> required", file=sys.stderr)
        return 2
    target = positional[0]
    config_dir = config_path.resolve().parent
    is_url = ("://" in target) or target.startswith("git@") or (target.endswith(".git") and not Path(target).exists())
    base_name = name_override or re.sub(r"[^A-Za-z0-9_.-]", "_", Path(target.rstrip("/")).name.removesuffix(".git"))
    if is_url and not Path(target).exists():
        dest = config_dir / base_name
        if not dest.exists():
            res = run_cmd(["git", "clone", target, str(dest)])
            if res.returncode != 0:
                print(f"sabo add: clone failed: {(res.stderr or '').strip()[:300]}", file=sys.stderr)
                return 1
        repo_path = str(dest.resolve())
    else:
        repo_path = str(Path(target).resolve())
        if not Path(repo_path, ".git").exists() and git(repo_path, "rev-parse", "--git-dir").returncode != 0:
            print(f"sabo add: not a git checkout: {repo_path}", file=sys.stderr)
            return 2
    if verify is None:
        verify = detect_verify(repo_path)
    repos = [r for r in cfg.get("repos", []) if r.get("name") != base_name]
    repos.append({"name": base_name, "path": repo_path, "verify": verify or ""})
    cfg["repos"] = repos
    write_toml(config_path, cfg)
    print(f"{base_name} {repo_path} verify={verify or ''}")
    return 0


def cmd_run(cfg, config_path, args):
    no_review = "--no-review" in args
    positional = [a for a in args if a != "--no-review"]
    if len(positional) < 2:
        print('usage: sabo run <repo> "<task>" [--no-review]', file=sys.stderr)
        return 2
    repo = find_repo(cfg, positional[0])
    if not repo:
        print(f"sabo run: unknown repo {positional[0]} (register with sabo add)", file=sys.stderr)
        return 2
    task_text = positional[1]
    conn = connect(state_db_path(cfg, config_path))
    ts = now_iso()
    cur = conn.execute(
        "INSERT INTO tasks (repo, repo_path, task, branch, session_id, state, no_review, created, updated)"
        " VALUES (?, ?, ?, '', '', 'queued', ?, ?, ?)",
        (repo.get("name", ""), repo.get("path", ""), task_text, 1 if no_review else 0, ts, ts))
    tid = cur.lastrowid
    conn.execute("UPDATE tasks SET branch = ?, session_id = ? WHERE id = ?",
                 (f"opencode/{tid}", f"ses_sabo_{tid}", tid))
    conn.commit()
    conn.close()
    print(f"{tid} queued repo={repo.get('name', '')} branch=opencode/{tid}")
    return 0


def cmd_status(cfg, config_path, args):
    conn = connect(state_db_path(cfg, config_path))
    rows = conn.execute("SELECT * FROM tasks ORDER BY id").fetchall()
    conn.close()
    for r in rows:
        print(f"{r['id']} {r['repo']} {r['state']} verify={r['verify'] or 'none'} "
              f"review={r['review'] or 'none'} pushed={r['pushed_sha'] or '-'} pr={r['pr_url'] or '-'}")
    return 0


def cmd_log(cfg, config_path, args):
    if not args:
        print("usage: sabo log <id>", file=sys.stderr)
        return 2
    conn = connect(state_db_path(cfg, config_path))
    task = get_task(conn, args[0])
    if not task:
        conn.close()
        print(f"sabo log: unknown task {args[0]}", file=sys.stderr)
        return 2
    print(f"task {task['id']} repo={task['repo']} state={task['state']} branch={task['branch']} "
          f"session={task['session_id']}")
    print(f"task: {task['task']}")
    print(f"verify={task['verify'] or 'none'} review={task['review'] or 'none'} "
          f"pushed={task['pushed_sha'] or '-'} pr={task['pr_url'] or '-'}")
    runs = conn.execute("SELECT * FROM runs WHERE task_id = ? ORDER BY id", (task["id"],)).fetchall()
    conn.close()
    for run in runs:
        ev = json.loads(run["evidence_json"] or "{}")
        print(f"== run {run['id']} lane={run['lane']} rc={run['rc']} started={run['started_at']}")
        for key in ("error", "stdout", "stderr", "cmd", "verdict", "bound_head"):
            if ev.get(key):
                print(f"-- {key}:")
                print(ev[key] if isinstance(ev[key], str) else json.dumps(ev[key], indent=1))
    return 0


def cmd_retry(cfg, config_path, args):
    if not args:
        print('usage: sabo retry <id> ["extra instruction"]', file=sys.stderr)
        return 2
    conn = connect(state_db_path(cfg, config_path))
    task = get_task(conn, args[0])
    if not task:
        conn.close()
        print(f"sabo retry: unknown task {args[0]}", file=sys.stderr)
        return 2
    extra = args[1] if len(args) > 1 else ""
    new_task = task["task"] + (f"\n[retry] {extra}" if extra else "\n[retry]")
    marks = ",".join("?" for _ in RETRYABLE_STATES)
    cur = conn.execute(f"UPDATE tasks SET state = 'queued', task = ?, updated = ? WHERE id = ? AND state IN ({marks})",
                       (new_task, now_iso(), task["id"], *RETRYABLE_STATES))
    conn.commit()
    ok = cur.rowcount == 1
    conn.close()
    if not ok:
        print(f"sabo retry: task {args[0]} not retryable from state {task['state']}", file=sys.stderr)
        return 1
    print(f"{args[0]} queued (retry, same branch/session)")
    return 0


def cmd_worker(cfg, config_path, args):
    once = "--once" in args
    db_path = state_db_path(cfg, config_path)
    conn = connect(db_path)
    recover_interrupted(conn)
    conn.close()
    gc_sessions(db_path.parent)
    threads = {}  # task_id -> (thread, repo_key)
    while True:
        cfg = load_config(config_path)
        poll = float(cfg["worker"].get("poll_seconds") or 5)
        conn = connect(db_path)
        rows = conn.execute("SELECT id, repo_path FROM tasks WHERE state = 'queued' ORDER BY id").fetchall()
        conn.close()
        active_repos = {key for _tid, (th, key) in threads.items() if th.is_alive()}
        launched = False
        for row in rows:
            if row["id"] in threads and threads[row["id"]][0].is_alive():
                continue
            key = canonical_repo_key(row["repo_path"])
            if key in active_repos:
                continue  # per-repo serialization: task WAITS queued, never fails blocked
            lock_path = repo_lock_path(db_path.parent, row["repo_path"])
            lock_path.parent.mkdir(parents=True, exist_ok=True)
            fd = open(lock_path, "a+")
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                fd.close()
                continue

            def target(tid=row["id"], fd=fd):
                try:
                    execute_task(cfg, config_path, db_path, tid)
                finally:
                    try:
                        fcntl.flock(fd, fcntl.LOCK_UN)
                    except OSError:
                        pass
                    fd.close()

            th = threading.Thread(target=target, daemon=True)
            threads[row["id"]] = (th, key)
            th.start()
            active_repos.add(key)
            launched = True
        alive = any(th.is_alive() for th, _k in threads.values())
        if once and not alive and not launched:
            break
        if once:
            time.sleep(0.05)
            continue
        time.sleep(poll)
    return 0


USAGE = """sabo - Python runner (v1 step 9a)

Usage: sabo [--config sabo.toml] <subcommand> [args...]
  add <git-url-or-path> [--verify "<cmd>"] [--name <name>]
  run <repo> "<task>" [--no-review]
  status
  log <id>
  retry <id> ["extra instruction"]
  worker [--once]
"""


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    config_path = Path("sabo.toml")
    rest = []
    i = 0
    while i < len(argv):
        if argv[i] == "--config" and i + 1 < len(argv):
            config_path = Path(argv[i + 1])
            i += 2
        else:
            rest.append(argv[i])
            i += 1
    if not rest or rest[0] in ("-h", "--help", "help"):
        print(USAGE, end="")
        return 0 if rest else 2
    cmd, args = rest[0], rest[1:]
    cfg = load_config(config_path)
    if cmd == "add":
        return cmd_add(cfg, config_path, args)
    if cmd == "run":
        return cmd_run(cfg, config_path, args)
    if cmd == "status":
        return cmd_status(cfg, config_path, args)
    if cmd == "log":
        return cmd_log(cfg, config_path, args)
    if cmd == "retry":
        return cmd_retry(cfg, config_path, args)
    if cmd == "worker":
        return cmd_worker(cfg, config_path, args)
    print(f"sabo: unknown subcommand: {cmd}", file=sys.stderr)
    print(USAGE, file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
