#!/usr/bin/env python3
"""sabo - Python+SQLite runner (v1 step 9a).

Stdlib only. CLI: add / run / status / log / retry / worker. Mirrors Bash
steps 2/3/7 (attach order, C2 rescue, verify gate, C4 review-repair, E4
fallback, PF5 local-only, guarded scan/commit/push/PR) behind one SQLite
state file + one sabo.toml. Config: state_db, [[repos]] name/path/verify,
[lanes] models + opencode_bin/gh_bin/gitleaks_bin, [worker] poll_seconds
(5), run_timeout_seconds (3600), verify_timeout_seconds (900), notify_url.
No env-var seams (F23). Spawn mirrors build_spawn_args (--session/--auto,
plan/review deny OPENCODE_CONFIG_CONTENT). Finalize cleanup on all paths.
Verdict = last non-empty line only (padding-strict); diffs from merge-base.

States: queued -> running -> verifying -> reviewing -> pushing -> done.
Terminal: failed, unverified (never done), pushed_no_pr (NOT done),
interrupted (worker-startup recovery; retry re-queues). Local-only
repos end done + local_only=1 (PF5), the only done-without-PR path.
"""

import fcntl
import hashlib
import json
import os
import re
import shutil
import signal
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
JUNK_SEGMENTS = {"node_modules", "__pycache__", ".ds_store"}
DIFF_CAP_BYTES = 61440
# Lane env injection ported verbatim from exec-spawn.sh _plan_cfg (S7):
# plan lanes deny shell/edit/grep + env reads but keep web tools;
# review lanes additionally deny webfetch/websearch.
PLAN_CFG = ('{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny",'
            '"*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow",'
            '"question":"allow","webfetch":"allow","websearch":"allow","shell":"deny","edit":"deny"}}}}')
REVIEW_CFG = ('{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny",'
              '"*.env.*":"deny","*.env.example":"allow"},"glob":"allow","grep":"deny","skill":"allow",'
              '"question":"allow","webfetch":"deny","websearch":"deny","shell":"deny","edit":"deny"}}}}')
# Worker stop (SHOULD 8): SIGINT/SIGTERM handler sets _STOP; spawn slices
# and the poll loop poll it (launches stop, child groups terminated).
_STOP = threading.Event()
_ACTIVE_PROCS = {}
_ACTIVE_LOCK = threading.Lock()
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
    """Tracked subprocess (new session, in _ACTIVE_PROCS for signal stop)."""
    try:
        proc = subprocess.Popen(argv, cwd=str(cwd) if cwd else None, env=env,
                                stdin=subprocess.PIPE if input_text is not None else None,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, start_new_session=True)
    except OSError as exc:
        return subprocess.CompletedProcess(argv, 127, "", str(exc))
    with _ACTIVE_LOCK:
        _ACTIVE_PROCS[proc.pid] = (proc, "")
    try:
        out, err = proc.communicate(input=input_text, timeout=timeout or None)
        return subprocess.CompletedProcess(argv, proc.returncode, out, err)
    except subprocess.TimeoutExpired:
        _rc, out, err = _kill_proc_group(proc, 124)
        return subprocess.CompletedProcess(argv, 124, out or "", err or "")
    finally:
        with _ACTIVE_LOCK:
            _ACTIVE_PROCS.pop(proc.pid, None)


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


PLATFORM_EXEMPT = ("ATTENTION.md", "RISK-LOG.md")


def effective_dirty(repo, platform=False):
    """Porcelain minus platform-root exempt paths (bash dirty_lines)."""
    text = dirty_text(repo)
    if not platform:
        return text
    return "".join(l for l in text.splitlines(keepends=True)
                   if l[3:].strip() not in PLATFORM_EXEMPT)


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


def spawn_opencode(cfg, repo_path, model, agent, session_id, prompt, timeout, lane_kind="build"):
    """Mirror build_spawn_args: run --standalone --agent <a> -m <m> --auto
    --session <id> <prompt> (v2 rejects --session-id). stderr separate;
    GH_TOKEN stripped; SABO_RUN_ID tagged. Plan/review lanes get the
    OPENCODE_CONFIG_CONTENT deny cfg; build lanes strip inherited cfg."""
    argv = [cfg["lanes"]["opencode_bin"], "run", "--standalone"]
    if agent:
        argv += ["--agent", agent]
    if model:
        argv += ["-m", model]
    argv.append("--auto")
    if session_id:
        argv += ["--session", session_id]
    argv.append(prompt)
    env = dict(os.environ)
    env.pop("GH_TOKEN", None)
    lane_cfg = {"review": REVIEW_CFG, "plan": PLAN_CFG}.get(lane_kind)
    if lane_cfg:
        env["OPENCODE_CONFIG_CONTENT"] = lane_cfg
    else:  # build lanes strip inherited cfg (bash env -u)
        env.pop("OPENCODE_CONFIG_CONTENT", None)
    tag = uuid.uuid4().hex
    env["SABO_RUN_ID"] = tag
    try:
        proc = subprocess.Popen(argv, cwd=str(repo_path), env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, start_new_session=True)
    except OSError as exc:
        return 127, "", str(exc), tag
    with _ACTIVE_LOCK:
        _ACTIVE_PROCS[proc.pid] = (proc, tag)
    out, err, rc = "", "", proc.returncode
    try:
        deadline = time.time() + timeout if timeout else None
        while True:
            try:
                out, err = proc.communicate(timeout=0.2)
                rc = proc.returncode
                break
            except subprocess.TimeoutExpired:
                pass
            if _STOP.is_set():
                rc, out, err = _kill_proc_group(proc, 130)
                err = (err or "") + "\n[sabo] stopped by signal\n"
                break
            if deadline is not None and time.time() >= deadline:
                rc, out, err = _kill_proc_group(proc, 124)
                err = (err or "") + "\n[sabo] spawn timeout\n"
                break
    finally:
        with _ACTIVE_LOCK:
            _ACTIVE_PROCS.pop(proc.pid, None)
    if _STOP.is_set() and rc < 0:  # child died by our TERM/KILL during stop
        rc = 130
    kill_tagged_leftovers(tag)
    return rc, out or "", err or "", tag


def _killpg(pid, sig):
    try:
        os.killpg(pid, sig)
    except OSError:
        pass


def _kill_proc_group(proc, rc):
    # TERM child group, grace, then KILL. Returns (rc, out, err).
    _killpg(proc.pid, 15)
    try:
        out, err = proc.communicate(timeout=3)
        return rc, out, err
    except Exception:
        pass
    _killpg(proc.pid, 9)
    try:
        out, err = proc.communicate(timeout=3)
    except Exception:
        out, err = "", ""
    return rc, out, err


def provider_match(stderr_text):
    tail = "\n".join((stderr_text or "").splitlines()[-50:])
    return bool(PROVIDER_RE.search(tail))


def resolve_gitleaks(cfg):
    val = cfg["lanes"].get("gitleaks_bin") or "gitleaks"
    if "/" in val:
        return val if Path(val).exists() else None
    return shutil.which(val)


# --- Scanner parity with scripts/scripted-commit.sh (SHOULD 5) -----------
# Faithful port: segment matchers (lowercased; pub/example carve-outs),
# -z R/C destination gating (D ungated), junk on NEW paths only.
# Unsupported subset: warn-only COMMIT_MAX_* guards (v1 step 2); resumed
# ranges get the gitleaks-only range scan at push (scripted_push_range).
EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbe4904"


def secret_name_match(path):
    """_scripted_secret_path_match: any segment match, case-insensitive."""
    for seg in path.split("/"):
        s = seg.lower()
        if s == "id_rsa.pub":
            continue
        if s == ".env" or s.startswith(".env."):
            if s.endswith(".example") or s.endswith(".sample"):
                continue
            return True
        if s.endswith(".pem") or s.endswith(".key") or s.startswith("id_rsa"):
            return True
    return False


def junk_name_match(path):
    """_scripted_junk_path_match: any segment in junk set, case-insensitive."""
    return any(seg.lower() in JUNK_SEGMENTS for seg in path.split("/"))


def parse_name_status_z(text):
    """[(status_token, path)] gating path = destination for R/C."""
    parts = text.split("\0")
    out = []
    i = 0
    while i < len(parts):
        status = parts[i]
        i += 1
        if not status:
            continue
        if status[0] in "RC":
            i += 1  # source path, ungated
            path = parts[i] if i < len(parts) else ""
            i += 1
        else:
            path = parts[i] if i < len(parts) else ""
            i += 1
        out.append((status, path))
    return out


def check_staged_paths(repo):
    """Bash refusal semantics: collect, unstage, refuse (rc21-equivalent)."""
    res = git(repo, "diff", "--cached", "--name-status", "-z")
    if res.returncode != 0:
        raise Fail("git diff --cached --name-status failed")
    secret, junk = [], []
    for status, path in parse_name_status_z(res.stdout):
        if not path or status == "D":
            continue
        if secret_name_match(path):
            secret.append(path)
        if status[0] == "A" or status[0] in "RC":
            if junk_name_match(path):
                junk.append(path)
    if secret:
        git(repo, "reset", "-q")
        raise Fail(f"credential-blocked path(s) by name: {' '.join(secret)}; unstaged, no commit")
    if junk:
        git(repo, "reset", "-q")
        raise Fail(f"BLOCKED-JUNK-PATH path(s) by name: {' '.join(junk)}; unstaged, no commit")


def resolve_scan_base(repo, branch):
    """Bash scan-base resolution order (recorded origin/<rec> or <rec>,
    then @{upstream}, then origin/<branch>, then origin/HEAD, else the
    empty tree). Returns a ref string usable with git show/diff."""
    recorded = git_out(repo, "config", "--get", f"branch.{branch}.opencodeBase")
    if recorded:
        if has_ref(repo, f"refs/remotes/origin/{recorded}"):
            return f"origin/{recorded}"
        if has_ref(repo, f"{recorded}^{{commit}}"):
            return recorded
    upstream = git_out(repo, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}")
    if upstream:
        return upstream
    if has_ref(repo, f"refs/remotes/origin/{branch}"):
        return f"origin/{branch}"
    head_ref = git_out(repo, "symbolic-ref", "refs/remotes/origin/HEAD")
    if head_ref and has_ref(repo, head_ref):
        return head_ref
    return EMPTY_TREE


def brief_secrets_scan(cfg, repo, branch, diff_u0):
    """Scanner 1: per-file hunk-aware added lines via checker
    --exceptions <base-ref copy> --label <path>."""
    checker = Path(__file__).resolve().parent / "check-brief-secrets.sh"
    if not checker.exists():
        raise Fail(f"missing sibling credential checker: {checker}")
    base = resolve_scan_base(repo, branch)
    with tempfile.TemporaryDirectory(prefix="sabo-exc-") as td:
        exc = Path(td) / "exceptions.tsv"
        exc.write_text("")
        exc_ref = f"{base}:scripts/secret-exceptions.tsv"
        if base != EMPTY_TREE and git(repo, "cat-file", "-e", exc_ref).returncode == 0:
            shown = git(repo, "show", f"{base}:scripts/secret-exceptions.tsv")
            if shown.returncode != 0:
                raise Fail(f"git show {base}:scripts/secret-exceptions.tsv failed")
            exc.write_text(shown.stdout)
        per_file, cur, in_hunk = {}, None, False
        for line in diff_u0.splitlines():
            if line.startswith("diff --git "):
                cur, in_hunk = None, False
            elif not in_hunk and line.startswith("+++ "):
                cur = line[4:]
                cur = None if cur == "/dev/null" else cur.removeprefix("b/")
                if cur:
                    per_file.setdefault(cur, [])
            elif line.startswith("@@"):
                in_hunk = True
            elif in_hunk and line.startswith("+") and cur:
                per_file.setdefault(cur, []).append(line[1:])
        for path, added in per_file.items():
            if not added:
                continue
            res = run_cmd(["bash", str(checker), "--exceptions", str(exc), "--label", path],
                          input_text="\n".join(added) + "\n")
            if res.returncode != 0:
                raise Fail(f"credential scan blocked (check-brief-secrets rc={res.returncode} file={path}): "
                           f"{(res.stderr or '').strip()[:200]}")


def gitleaks_detect_scan(cfg, diff_text, label):
    """Scanner 2 (staged): REQUIRED gitleaks detect on the diff text with
    version-defensive flags probed from `gitleaks detect --help`."""
    gl = resolve_gitleaks(cfg)
    if not gl:
        raise Fail(f"credential scan blocked ({label}): gitleaks not on PATH; scanner required "
                   "(install pinned gitleaks or set lanes.gitleaks_bin in sabo.toml)")
    help_res = run_cmd([gl, "detect", "--help"])
    help_text = (help_res.stdout or "") + (help_res.stderr or "")
    flags = []
    if "--no-git" in help_text:
        flags.append("--no-git")
    if "--redact" in help_text:
        flags.append("--redact")
    with tempfile.TemporaryDirectory(prefix="sabo-scan-") as td:
        patch = Path(td) / "diff.patch"
        patch.write_text(diff_text, encoding="utf-8", errors="replace")
        res = run_cmd([gl, "detect", "--source", str(patch), *flags])
    if res.returncode != 0:
        raise Fail(f"credential scan blocked ({label}): gitleaks rc={res.returncode} "
                   f"{(res.stderr or res.stdout or '').strip()[:300]}")


def gitleaks_range_scan(cfg, repo, branch):
    """Pre-push range scan, gitleaks only (bash): `gitleaks git
    --log-opts=<base>..HEAD` when help advertises it, else detect on the
    range diff. Empty range skips."""
    base = resolve_scan_base(repo, branch)
    rng = f"{base}..HEAD"
    if not git_out(repo, "rev-list", "-n", "1", rng):
        return
    gl = resolve_gitleaks(cfg)
    if not gl:
        raise Fail("credential range scan blocked: gitleaks not on PATH; scanner required")
    help_res = run_cmd([gl, "git", "--help"])
    help_text = (help_res.stdout or "") + (help_res.stderr or "")
    if "--log-opts" in help_text:
        extra = ["--redact"] if "--redact" in help_text else []
        res = run_cmd([gl, "git", f"--log-opts={rng}", *extra], cwd=repo)
        if res.returncode != 0: raise Fail(f"credential range scan blocked (rc={res.returncode}, {rng})")
        return
    diff_text = git(repo, "diff", "--text", base, "HEAD").stdout
    gitleaks_detect_scan(cfg, diff_text, f"range {rng}")


def scan_staged(cfg, repo, branch, staged_text, staged_u0):
    brief_secrets_scan(cfg, repo, branch, staged_u0)
    gitleaks_detect_scan(cfg, staged_text, "staged diff")


def commit_local(cfg, repo, branch, ticket, message, empty_at, platform=False):
    """Guarded stage/scan/commit (no push). Returns HEAD sha; empty patch
    means HEAD == empty_at (merge-base of the branch point)."""
    git(repo, "add", "-A", check=True)
    if platform:
        git(repo, "reset", "-q", "--", "ATTENTION.md", "RISK-LOG.md")
    check_staged_paths(repo)
    staged = git(repo, "diff", "--cached", "--text").stdout
    if staged.strip():
        staged_u0 = git(repo, "diff", "--cached", "--text", "-U0", "--no-color",
                        "--no-ext-diff", "--no-textconv").stdout
        scan_staged(cfg, repo, branch, staged, staged_u0)
        res = run_cmd(["git", "-C", str(repo), "-c", "user.name=sabo", "-c",
                       "user.email=sabo@localhost", "commit", "-q", "-m", message])
        if res.returncode != 0:
            git(repo, "reset", "-q")
            raise Fail(f"git commit failed rc={res.returncode}: {(res.stderr or '').strip()[:300]}")
    head = git_out(repo, "rev-parse", "HEAD")
    if head == empty_at:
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


def attach_branch(repo, branch, platform=False):
    """local -> origin -> base order; divergence stops pre-spawn.
    Returns (base_name, base_sha, pre_head, has_origin, merge_base_sha);
    merge_base_sha = git merge-base <resolved base ref> HEAD at attach
    (the recorded-base branch point used for review/push diffs, so a
    base that advanced after branching never leaks into the diff)."""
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
        raise Fail(f"recorded base {recorded} != current base {base_name} on {branch}; merge base and rerun")
    if effective_dirty(repo, platform).strip():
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
            raise Fail(f"diverged local {branch} {local_sha} vs origin {origin_sha}; stopping pre-spawn")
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
    merge_base_sha = git_out(repo, "merge-base", base_ref, "HEAD") or base_sha
    return base_name, base_sha, pre_head, has_origin, merge_base_sha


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
    """F18: active tasks with dead/absent/own pid -> interrupted (never
    auto-resumed; completed tasks untouched)."""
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
        if not alive and cas(conn, row["id"], ACTIVE_STATES, "interrupted", pid=None):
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
        self.config_dir = Path(config_path).resolve().parent
        self.is_platform = self.repo.resolve() == self.config_dir
        self.run_timeout = int(cfg["worker"].get("run_timeout_seconds") or 0)
        self.verify_timeout = int(cfg["worker"].get("verify_timeout_seconds") or 900)
        # finalize-cleanup state (set as the pipeline progresses)
        self.start_branch = ""
        self.base_name = ""
        self.merge_base_sha = ""
        self.attached = False
        self.spawned = False
        self.review_round = 0

    # -- spawn helpers -------------------------------------------------
    def spawn(self, lane_label, model, agent, prompt):
        lane_kind = "review" if lane_label.startswith("review") else "build"
        session_id = self.session_id
        if lane_kind == "review":
            # Bash P2-2: review sessions are ephemeral per dispatch.
            self.review_round += 1
            session_id = f"{self.session_id}_review{self.review_round}_{uuid.uuid4().hex[:8]}"
        ev = {"prompt": prompt[:2000], "session_id": session_id, "model": model, "agent": agent}
        run_id = journal_start(self.conn, self.task["id"], lane_label, ev)
        self.spawned = True
        rc, out, err, tag = spawn_opencode(self.cfg, self.repo, model, agent,
                                           session_id, prompt, self.run_timeout,
                                           lane_kind=lane_kind)
        journal_end(self.conn, run_id, rc, {**ev, "stdout": out, "stderr": err, "run_tag": tag})
        if rc == 130 and _STOP.is_set():  # graceful stop: leave task active for F18 recovery
            raise InterruptedError("worker stopped by signal")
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
    def review_once(self, merge_base_sha):
        """C5 wrapper-bound verdict: ONLY the last non-empty line counts
        (trailing prose after the marker = malformed/unverified, bash
        record_review_verdict parity). Diff is merge-base..head."""
        head_before = git_out(self.repo, "rev-parse", "HEAD")
        rng = f"{merge_base_sha}..{head_before}"
        diff = git(self.repo, "diff", rng).stdout if head_before else ""
        files = git(self.repo, "diff", "--name-only", rng).stdout if head_before else ""
        trunc = ""
        if len(diff.encode(errors="replace")) > DIFF_CAP_BYTES:
            diff = diff.encode(errors="replace")[:DIFF_CAP_BYTES].decode(errors="replace")
            trunc = "\n[diff truncated at 61440 bytes]\n"
        prompt = (f"Review ticket {self.ticket} on branch {self.branch} at head {head_before}.\n"
                  f"Scope: {self.task['repo']}\nChanged files:\n{files}{trunc}\nDiff:\n{diff}\n"
                  "End with exactly one verdict line as the last non-empty line:\n"
                  "SABO_RESULT status=approved\nor\nSABO_RESULT status=rejected")
        rc, out, _err, run_id = self.spawn("review", self.cfg["lanes"].get("review", ""), "plan", prompt)
        last = ""
        for line in out.splitlines():
            if line.strip():  # selection only; compare below is padding-strict (C5 strips CR only)
                last = line.rstrip("\r\n")
        verdict = "unverified"
        if last == "SABO_RESULT status=approved":
            verdict = "approved"
        elif last == "SABO_RESULT status=rejected":
            verdict = "rejected"
        head_after = git_out(self.repo, "rev-parse", "HEAD")
        if rc != 0 or head_after != head_before:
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
            stash_args = ["stash", "push", "--include-untracked", "-m", f"sabo fallback ticket={self.ticket}"]
            if self.is_platform:
                stash_args += ["--", ":!ATTENTION.md", ":!RISK-LOG.md"]
            res = git(self.repo, *stash_args)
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

    # -- finalize cleanup (F04) -------------------------------------------
    def finalize_cleanup(self):
        """Finally cleanup (all paths): scan -> stash/patch/quarantine ->
        restore starting/base branch, verify clean. Never raises."""
        ev = {}
        run_id = None
        try:
            run_id = journal_start(self.conn, self.task["id"], "finalize", {"phase": "cleanup"})
            cur = git_out(self.repo, "branch", "--show-current")
            sb = self.start_branch
            restore = sb if sb and not sb.startswith("opencode/") else self.base_name
            took = self.attached or self.spawned or (  # checkout ever taken?
                cur == self.branch and self.start_branch and self.start_branch != self.branch)
            if took and effective_dirty(self.repo, self.is_platform).strip():
                self._preserve_dirty(ev)
            cur = git_out(self.repo, "branch", "--show-current")
            dirty_now = effective_dirty(self.repo, self.is_platform).strip()
            if took and restore and cur != restore and not dirty_now:
                ev["checkout_rc"] = git(self.repo, "checkout", "-q", restore).returncode
            ev["branch_after"] = git_out(self.repo, "branch", "--show-current")
            ev["clean"] = not dirty_now
        except Exception as exc:  # cleanup must never mask the outcome
            ev["cleanup_error"] = repr(exc)
        try:
            if run_id is not None: journal_end(self.conn, run_id, 0, ev)
        except Exception:
            pass
        return ev

    def _preserve_dirty(self, ev):
        """Scan-before-store: junk->0600 patch+reset; clean->stash -u; hit->quarantine."""
        repo = self.repo
        excludes = []
        if self.is_platform:
            excludes = [":!ATTENTION.md", ":!RISK-LOG.md"]
        res = git(repo, "status", "--porcelain", "-z")
        paths, secret_hit, junk_hit = [], "", ""
        if res.returncode == 0:
            toks = res.stdout.split("\0")
            i = 0
            while i < len(toks):
                entry = toks[i]
                i += 1
                if len(entry) < 4:
                    continue
                xy, path = entry[:2], entry[3:]
                if xy[0] in "RC" and i < len(toks):
                    i += 1  # -z rename/copy: orig-path token follows, ungated
                if xy == " D" or xy == "D ":
                    continue
                paths.append(path)
                if secret_name_match(path):
                    secret_hit = path
                if ("?" in xy or "A" in xy or "R" in xy or "C" in xy) and junk_name_match(path):
                    junk_hit = path
        add_args = ["add", "-N", "-A"] + (["--"] + excludes if excludes else [])
        git(repo, *add_args)
        diff_u0 = git(repo, "diff", "HEAD", "--text", "-U0", "--no-color",
                      "--no-ext-diff", "--no-textconv").stdout
        try:
            brief_secrets_scan(self.cfg, repo, self.branch, diff_u0)
            full_diff = git(repo, "diff", "HEAD", "--text").stdout
            gitleaks_detect_scan(self.cfg, full_diff, "finalize dirty diff")
        except Fail as exc:
            git(repo, "reset", "-q")
            ev["quarantine"] = f"scan-blocked: {exc}"
            return
        if secret_hit:
            git(repo, "reset", "-q")
            ev["quarantine"] = f"secret path by name: {secret_hit}"
            return
        if junk_hit:
            patch_dir = self.state_dir / "runs" / self.ticket
            patch_dir.mkdir(parents=True, exist_ok=True)
            patch_path = patch_dir / "blocked.patch"
            fd = os.open(patch_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            os.write(fd, (full_diff or "").encode(errors="replace"))
            os.close(fd)
            git(repo, "reset", "--hard", "-q", "HEAD")
            clean_args = ["clean", "-fd", "-q"]
            if self.is_platform:
                clean_args += ["-e", "ATTENTION.md", "-e", "RISK-LOG.md"]
            git(repo, *clean_args)
            ev["patch"] = str(patch_path)
            ev["junk_path"] = junk_hit
            return
        git(repo, "reset", "-q")
        stash_args = ["stash", "push", "--include-untracked", "-m", f"sabo-runner-{self.ticket}"]
        if excludes:
            stash_args += ["--"] + excludes
        res = git(repo, *stash_args)
        if res.returncode == 0:
            ref = git_out(repo, "rev-parse", "stash@{0}")
            ev["stash_ref"] = ref or "unknown"
        else:
            ev["stash_failed"] = (res.stderr or "").strip()[:200]

    # -- main pipeline -----------------------------------------------------
    def execute(self):
        tid = self.task["id"]  # already claimed queued->running by execute_task
        try:
            self.start_branch = git_out(self.repo, "branch", "--show-current")
            session_dir = self.state_dir / "sessions" / self.session_id
            session_dir.mkdir(parents=True, exist_ok=True)
            (session_dir / "session-created").touch(exist_ok=True)
            base_name, base_sha, pre_head, has_origin, merge_base_sha = attach_branch(
                self.repo, self.branch, platform=self.is_platform)
            self.base_name = base_name
            self.merge_base_sha = merge_base_sha
            self.attached = True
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
            head = commit_local(self.cfg, self.repo, self.branch, self.ticket, message,
                                merge_base_sha, platform=self.is_platform)
            review_state = "skipped"
            if not no_review:
                rounds = 0
                while True:
                    verdict, findings = self.review_once(merge_base_sha)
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
                    head = commit_local(self.cfg, self.repo, self.branch, self.ticket, message,
                                        merge_base_sha, platform=self.is_platform)
            cas(self.conn, tid, {"reviewing", "verifying"}, "pushing", review=review_state)
            self.push_and_pr(base_name, base_sha, has_origin, head, review_state)
        finally:
            self.finalize_cleanup()

    def push_and_pr(self, base_name, base_sha, has_origin, head, review_state):
        tid = self.task["id"]
        if has_origin:
            gitleaks_range_scan(self.cfg, self.repo, self.branch)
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


def _fallback_fail(conn, task_id, reason):
    """Construction died: CAS only queued or OUR running row (pid guard)."""
    run_id = journal_start(conn, task_id, "build", {"error": reason, "setup": True})
    journal_end(conn, run_id, 1, {"error": reason, "setup": True})
    marks = ",".join("?" for _ in ACTIVE_STATES)
    conn.execute(f"UPDATE tasks SET state = 'failed', updated = ? WHERE id = ? AND "
                 f"(state = 'queued' OR (state IN ({marks}) AND pid = ?))",
                 (now_iso(), task_id, *ACTIVE_STATES, os.getpid()))
    conn.commit()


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
        # Claim BEFORE Executor construction: constructor failure then hits our own running row.
        if not cas(conn, task_id, {"queued"}, "running", pid=os.getpid()):
            return
        ex = None
        try:
            ex = Executor(cfg, config_path, conn, task)
            ex.execute()
        except InterruptedError:
            pass  # signal stop: task stays active; next worker start marks interrupted
        except Exception as exc:  # Fail or setup error: fail w/ evidence, worker survives
            reason = str(exc) if isinstance(exc, Fail) else f"internal: {exc!r}"
            try:
                ex.fail(reason) if ex is not None else _fallback_fail(conn, task_id, reason)
            except Exception:
                _fallback_fail(conn, task_id, reason)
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
        for key in ("error", "stdout", "stderr", "cmd", "verdict", "bound_head",
                    "stash_ref", "patch", "quarantine", "clean", "branch_after", "junk_path"):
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
    old_handlers = {}
    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            old_handlers[sig] = signal.signal(sig, lambda *_a: _STOP.set())
        except (ValueError, OSError):
            pass
    threads = {}  # task_id -> (thread, repo_key)
    rc = 0
    try:
        conn = connect(db_path)
        recover_interrupted(conn)
        conn.close()
        gc_sessions(db_path.parent)
        failures = 0
        poll = 5
        while True:
            if _STOP.is_set():
                rc = 130
                break
            try:
                cfg = load_config(config_path)
                poll = float(cfg["worker"].get("poll_seconds") or 5)
                conn = connect(db_path)
                rows = conn.execute("SELECT id, repo_path FROM tasks WHERE state = 'queued' ORDER BY id").fetchall()
                conn.close()
                failures = 0
            except Exception as exc:  # poll iteration guarded: log, backoff, continue
                failures += 1
                print(f"sabo worker: poll error ({exc!r}); backing off", file=sys.stderr, flush=True)
                if once:
                    break
                _STOP.wait(min(poll * (2 ** min(failures, 4)), 60))
                continue
            active_repos = {key for _tid, (th, key) in threads.items() if th.is_alive()}
            launched = False
            for row in rows:
                if _STOP.is_set():
                    break
                if row["id"] in threads and threads[row["id"]][0].is_alive():
                    continue
                try:
                    key = canonical_repo_key(row["repo_path"])
                except Exception:
                    continue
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

                def target(tid=row["id"], fd=fd, cfg_snapshot=cfg):  # thread guard below
                    try:
                        execute_task(cfg_snapshot, config_path, db_path, tid)
                    except Exception as exc:  # thread guard: worker loop survives
                        print(f"sabo worker: task {tid} thread error ({exc!r})", file=sys.stderr, flush=True)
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
            if _STOP.is_set():
                rc = 130
                break
            if once:
                time.sleep(0.05)
                continue
            _STOP.wait(poll)
    finally:
        if _STOP.is_set():
            # Stop launches done; terminate active child groups, kill
            # tagged orphans, bounded join, then restore handlers.
            tags = []
            with _ACTIVE_LOCK:
                procs = list(_ACTIVE_PROCS.values())
            for proc, tag in procs:
                tags.append(tag)
                _killpg(proc.pid, 15)
            deadline = time.time() + 10
            for th, _k in threads.values():
                th.join(timeout=max(0, deadline - time.time()))
            for tag in tags:
                kill_tagged_leftovers(tag)
            rc = 130
        for sig, handler in old_handlers.items():
            try:
                signal.signal(sig, handler)
            except (ValueError, OSError):
                pass
    return rc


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
