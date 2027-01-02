#!/usr/bin/env python3
"""sabo - Python+SQLite runner (v1 steps 9a/9b). Stdlib only; one sabo.toml + one SQLite DB.
CLI: init/add/run/status/log/retry/worker. No env seams (F23) except gh-agent.env load.
Verdict = last non-empty line (padding-strict); diffs from merge-base; finalize cleanup all paths.
States queued->running->verifying->pushing->reviewing->pushing->done; terminal failed/unverified/pushed_no_pr/interrupted.
Local-only verify=pass ends done+local_only=1 (PF5), the only done-without-PR path; verify=none ends unverified (D1).
"""

import errno, fcntl, hashlib, json, os, re, shutil, signal, sqlite3, subprocess, sys, tempfile, threading, time, tomllib, urllib.request, uuid  # noqa: E401 (compact header, cap-driven)
from pathlib import Path

ACTIVE_STATES = ("running", "verifying", "reviewing", "pushing")
RETRYABLE_STATES = ("failed", "unverified", "interrupted", "pushed_no_pr", "done")
PROVIDER_RE = re.compile(
    r"provider[\s\W]{0,4}(error|unavailable|failed|failure)|rate[ _-]?limit|overloaded|too many requests"
    r"|(http|status|code)[^0-9]{0,4}(429|502|503|529)([^0-9]|$)|connection (reset|refused|timed out|closed|error)"
    r"|service unavailable|temporarily unavailable|upstream (error|unavailable)|network (error|unreachable)|api connection|timed out",
    re.IGNORECASE)
JUNK_SEGMENTS = {"node_modules", "__pycache__", ".ds_store"}
DIFF_CAP_BYTES = 61440
UNTRACKED_CAP_BYTES = 1048576  # per-file untracked hash cap; size suffix catches appends past cap
REVIEW_CFG = ('{"agent":{"plan":{"permission":{"*":"deny","read":{"*":"allow","*.env":"deny",'
              '"*.env.*":"deny","*.env.example":"allow","*.env.sample":"allow","*.env.template":"allow"},"glob":"allow","grep":"deny","skill":"allow",'
              '"question":"allow","webfetch":"deny","websearch":"deny","shell":"deny","edit":"deny"}}}}')
_STOP = threading.Event()  # SIGINT/SIGTERM stop flag (spawn slices + poll loop)
_ACTIVE_PROCS = {}
_ACTIVE_LOCK = threading.Lock()
SCHEMA = """
CREATE TABLE IF NOT EXISTS tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, repo TEXT NOT NULL,
  repo_path TEXT NOT NULL, task TEXT NOT NULL, branch TEXT NOT NULL, session_id TEXT NOT NULL,
  state TEXT NOT NULL, verify TEXT NOT NULL DEFAULT '', review TEXT NOT NULL DEFAULT '',
  pushed_sha TEXT NOT NULL DEFAULT '', pr_url TEXT NOT NULL DEFAULT '', no_review INTEGER NOT NULL DEFAULT 0,
  pid INTEGER, pid_start INTEGER, fail_streak INTEGER NOT NULL DEFAULT 0, created TEXT NOT NULL, updated TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER NOT NULL,
  lane TEXT NOT NULL, started_at TEXT NOT NULL, ended_at TEXT, rc INTEGER, evidence_json TEXT NOT NULL DEFAULT '{}');
CREATE INDEX IF NOT EXISTS idx_tasks_state ON tasks(state);"""
class Fail(Exception): pass
TIMEOUT_DEFAULTS = {"poll_seconds": 5, "run_timeout_seconds": 3600, "verify_timeout_seconds": 900,
                    "net_timeout_seconds": 120, "review_timeout_seconds": 900}
STATE_MAX_DEFAULT = 16106127360
def _nonneg_int(raw, key, default, unit=""):
    if raw in (None, ""): return default
    try: val = int(raw) if not isinstance(raw, float) or raw.is_integer() else -1
    except (TypeError, ValueError, OverflowError): val = -1
    if isinstance(raw, bool) or val < 0: raise Fail(f"invalid [worker] {key}={raw!r}: expected non-negative integer{unit}")
    return val
def _timeout_seconds(raw, key, default): return _nonneg_int(raw, key, default, " seconds")
def _state_max_bytes(raw): return _nonneg_int(raw, "state_max_bytes", STATE_MAX_DEFAULT, " bytes")
def _worker_timeout(cfg, key, default): return _timeout_seconds((cfg.get("worker") or {}).get(key), key, default)
def _worker_state_max(cfg): return _state_max_bytes((cfg.get("worker") or {}).get("state_max_bytes"))
def toml_str(value):
    return json.dumps(str(value), ensure_ascii=False)
def write_toml(path, cfg):  # init-create only (C12: cmd_add rewrites [[repos]] blocks in place, never full-rewrite)
    lines = []
    if cfg.get("state_db"): lines.append(f"state_db = {toml_str(cfg['state_db'])}")
    if cfg.get("workspace"): lines.append(f"workspace = {toml_str(cfg['workspace'])}")
    for repo in cfg.get("repos", []):
        lines += ["", "[[repos]]", f"name = {toml_str(repo.get('name', ''))}", f"path = {toml_str(repo.get('path', ''))}", f"verify = {toml_str(repo.get('verify', ''))}"]
        if repo.get("base"): lines.append(f"base = {toml_str(repo['base'])}")
    lanes = cfg.get("lanes", {})
    lines += ["", "[lanes]"]
    for key in ("build", "review", "plan", "build_fallback", "opencode_bin", "gh_bin", "gitleaks_bin"): lines.append(f"{key} = {toml_str(lanes.get(key, ''))}")
    worker = cfg.get("worker", {})
    lines += ["", "[worker]"]
    for key in ("poll_seconds", "run_timeout_seconds", "verify_timeout_seconds", "net_timeout_seconds", "review_timeout_seconds"): lines.append(f"{key} = {_worker_timeout(cfg, key, TIMEOUT_DEFAULTS.get(key, 0))}")
    lines.append(f"state_max_bytes = {_worker_state_max(cfg)}")
    lines.append(f"notify_url = {toml_str(worker.get('notify_url', ''))}")
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
def load_config(path):
    cfg = {"repos": [], "state_db": ".sabo/state.db", "workspace": "",
           "lanes": {"build": "", "review": "", "plan": "", "build_fallback": "",
                     "opencode_bin": "opencode", "gh_bin": "gh", "gitleaks_bin": "gitleaks"},
           "worker": {"poll_seconds": 5, "run_timeout_seconds": 3600, "net_timeout_seconds": 120, "review_timeout_seconds": 900, "verify_timeout_seconds": 900, "state_max_bytes": STATE_MAX_DEFAULT, "notify_url": ""}}
    if path.exists():
        with path.open("rb") as fh:
            raw = tomllib.load(fh)
        for key in ("state_db", "workspace", "opencode_bin", "gh_bin", "gitleaks_bin"):
            if isinstance(raw.get(key), str) and raw[key]:
                cfg[key] = raw[key]
        for key in raw.get("lanes", {}):
            if isinstance(raw["lanes"][key], str):
                cfg["lanes"][key] = raw["lanes"][key]
        for key in ("poll_seconds","run_timeout_seconds","verify_timeout_seconds","net_timeout_seconds","review_timeout_seconds","state_max_bytes","notify_url"):
            if key in raw.get("worker", {}):
                cfg["worker"][key] = raw["worker"][key]
        cfg["repos"] = [r for r in raw.get("repos", []) if isinstance(r, dict)]
    for key, dflt in TIMEOUT_DEFAULTS.items(): cfg["worker"][key] = _worker_timeout(cfg, key, dflt)  # fail-clean: Fail names the key, never bare ValueError
    cfg["worker"]["state_max_bytes"] = _worker_state_max(cfg)
    for key, dflt in {"opencode_bin": "opencode", "gh_bin": "gh", "gitleaks_bin": "gitleaks"}.items():
        val = cfg["lanes"].get(key) or cfg.get(key) or ""; cfg["lanes"][key] = val if isinstance(val, str) and val else dflt
    return cfg
def state_db_path(cfg, config_path):
    raw = cfg.get("state_db") or ".sabo/state.db"; p = Path(raw)
    return p if p.is_absolute() else config_path.resolve().parent / p
def connect(db_path):
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path), timeout=30); conn.row_factory = sqlite3.Row
    for pragma in ("journal_mode=WAL", "busy_timeout=30000"): conn.execute(f"PRAGMA {pragma}")
    conn.executescript(SCHEMA); cols = {r[1] for r in conn.execute("PRAGMA table_info(tasks)")}
    for col, ddl in (("fail_streak", "INTEGER NOT NULL DEFAULT 0"), ("pid_start", "INTEGER")):
        if col not in cols: conn.execute(f"ALTER TABLE tasks ADD COLUMN {col} {ddl}")
    conn.commit(); return conn
def pid_start_time(pid):
    try: return int(Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[19])  # field 22
    except Exception: return None
def _pid_probe(pid):  # legacy alive probe: kill(pid,0); EPERM = live
    try: os.kill(pid, 0); return True
    except ProcessLookupError: return False
    except OSError as exc: return isinstance(exc, PermissionError)
def cas(conn, task_id, expected, new_state, **fields):
    allowed = {"verify", "review", "pushed_sha", "pr_url", "pid", "pid_start", "repo_path", "task"}
    sets = ["state = ?", "updated = ?"]
    if new_state == "failed": sets.append("fail_streak = COALESCE(fail_streak, 0) + 1")  # interrupted: streak untouched (documented choice)
    elif new_state in ("done", "unverified", "pushed_no_pr"): sets.append("fail_streak = 0")
    vals = [new_state, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())]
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
def journal_start(conn, task_id, lane, evidence):
    cur = conn.execute("INSERT INTO runs (task_id, lane, started_at, evidence_json) VALUES (?, ?, ?, ?)",
                       (task_id, lane, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                        json.dumps(redact_ev(evidence))))
    conn.commit()
    return cur.lastrowid
def journal_end(conn, run_id, rc, evidence):
    conn.execute("UPDATE runs SET ended_at = ?, rc = ?, evidence_json = ? WHERE id = ?",
                 (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), rc, json.dumps(redact_ev(evidence)), run_id))
    conn.commit()
def _persist_journal_failure(conn, task_id, run_id):
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()); ev = '{"redaction_failed": true}'
    try:
        if run_id: conn.execute("UPDATE runs SET ended_at=?, rc=1, evidence_json=? WHERE id=?", (now, ev, run_id))
        else: conn.execute("INSERT INTO runs (task_id,lane,started_at,ended_at,rc,evidence_json) VALUES (?, 'finalize', ?, ?, 1, ?)", (task_id, now, now, ev))
        conn.commit()
    except Exception: pass
def merge_evidence(conn, run_id, **extra):
    row = conn.execute("SELECT evidence_json FROM runs WHERE id = ?", (run_id,)).fetchone()
    ev = json.loads(row["evidence_json"]) if row else {}
    ev.update(redact_ev(extra))
    conn.execute("UPDATE runs SET evidence_json = ? WHERE id = ?", (json.dumps(ev), run_id)); conn.commit()
    return ev
def run_cmd(argv, cwd=None, timeout=0, env=None, input_text=None):
    try:
        proc = subprocess.Popen(argv, cwd=str(cwd) if cwd else None, env=env,
                                stdin=subprocess.PIPE if input_text is not None else None,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                text=True, start_new_session=True)
    except OSError as exc:
        return subprocess.CompletedProcess(argv, 127, "", str(exc))
    with _ACTIVE_LOCK:
        _ACTIVE_PROCS[proc.pid] = (proc, (env or {}).get("SABO_RUN_ID", ""))
    try:
        out, err = proc.communicate(input=input_text, timeout=timeout or None)
        return subprocess.CompletedProcess(argv, proc.returncode, out, err)
    except subprocess.TimeoutExpired:
        _rc, out, err = _kill_proc_group(proc, 124)
        return subprocess.CompletedProcess(argv, 124, out or "", err or "")
    finally:
        with _ACTIVE_LOCK:
            _ACTIVE_PROCS.pop(proc.pid, None)
def redact_text(text):
    if not isinstance(text, str) or not text: return text
    reg = Path(__file__).resolve().parent / "secret-registry.sh"
    if not reg.exists(): raise Fail(f"redaction failed (fail-closed): missing {reg}")
    res = run_cmd(["bash", str(reg), "redact", "--all"], input_text=text)
    if res.returncode != 0: raise Fail("redaction failed (fail-closed): secret-registry redact failed; refusing to journal raw text")
    return res.stdout
def redact_ev(ev):
    return {k: redact_text(v) if isinstance(v, str) else v for k, v in ev.items()}

_TRUST = {}
def trust_block():
    if "v" not in _TRUST:
        p = Path(__file__).resolve().parent / "trust-preamble.txt"
        try:
            _TRUST["v"] = p.read_text(encoding="utf-8")
        except OSError as exc:
            raise Fail(f"missing trust preamble: {p} ({exc})")
        if not _TRUST["v"].strip(): raise Fail(f"empty trust preamble: {p}")
    return _TRUST["v"]
def git(repo, *args, check=False, timeout=0):
    res = run_cmd(["git", "-C", str(repo), *args], timeout=timeout)
    if check and res.returncode != 0: raise Fail(f"git {' '.join(args)} failed rc={res.returncode}: {(res.stderr or '').strip()[:300]}")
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
    if res.returncode != 0: raise Fail(f"git status failed in {repo} rc={res.returncode}")
    return res.stdout

PLATFORM_EXEMPT = ("ATTENTION.md", "RISK-LOG.md")
def effective_dirty(repo, platform=False):
    text = dirty_text(repo)
    if not platform: return text
    return "".join(ln for ln in text.splitlines(keepends=True)
                   if ln[3:].strip() not in PLATFORM_EXEMPT)
def canonical_repo_key(repo_path):
    res = git(repo_path, "rev-parse", "--git-common-dir")
    if res.returncode == 0 and res.stdout.strip():
        common = Path(res.stdout.strip())
        if not common.is_absolute(): common = Path(repo_path) / common
        return str(common.resolve())
    return str(Path(repo_path).resolve())
def repo_lock_path(state_dir, repo_path):
    digest = hashlib.sha1(canonical_repo_key(repo_path).encode()).hexdigest()
    return state_dir / "locks" / f"{digest}.lock"
def kill_tagged_leftovers(tag):
    if not tag or not Path("/proc").is_dir(): return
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
        if not entry.name.isdigit() or int(entry.name) in skip: continue
        try:
            env = (entry / "environ").read_bytes()
        except OSError:
            continue
        if f"SABO_RUN_ID={tag}".encode() in env.split(b"\0"): victims.append(int(entry.name))
    for pid in victims:
        try:
            os.kill(pid, 15)
        except OSError:
            pass
    deadline = time.time() + 2
    for pid in victims:
        while time.time() < deadline and Path(f"/proc/{pid}").exists(): time.sleep(0.05)
        if Path(f"/proc/{pid}").exists():
            try:
                os.kill(pid, 9)
            except OSError: pass

def _pin_xdg(env, root):  # D5+R5b: per-session XDG quartet 0700; auth symlink -> real auth; config/opencode -> shared real config (resolved pre-pin)
    auth = Path(env.get("OPENCODE_AUTH_FILE") or (Path(env.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "opencode" / "auth.json"))
    real_cfg = Path(env.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "opencode"
    data, state, cache, config = root / "data", root / "state", root / "cache", root / "config"
    for d in (root, data, data / "opencode", state, cache, config):
        d.mkdir(parents=True, exist_ok=True); os.chmod(d, 0o700)
    link = data / "opencode" / "auth.json"
    if auth.is_file() and auth.resolve() != link.resolve():
        link.unlink(missing_ok=True)
        if not link.is_symlink(): link.symlink_to(auth)
    cfg_link = config / "opencode"
    if cfg_link.is_symlink() and cfg_link.resolve() != real_cfg.resolve(): cfg_link.unlink()
    if not cfg_link.is_symlink() and not cfg_link.exists(): cfg_link.symlink_to(real_cfg)
    env.update(XDG_STATE_HOME=str(state), XDG_CACHE_HOME=str(cache), XDG_CONFIG_HOME=str(config), OPENCODE_DISABLE_AUTOUPDATE="1")  # DATA stays ambient (epic un-pin: pinning XDG_DATA_HOME breaks opencode-go resolution); CONFIG pinned+symlinked per R5b
    return env

def _spawn_env(tag, lane_kind="build", session_dir=None):
    env = dict(os.environ); env.pop("GH_TOKEN", None); env["SABO_RUN_ID"] = tag or uuid.uuid4().hex
    if lane_kind == "review": env["OPENCODE_CONFIG_CONTENT"] = REVIEW_CFG
    else: env.pop("OPENCODE_CONFIG_CONTENT", None)  # build lanes strip inherited cfg (bash env -u)
    if session_dir: _pin_xdg(env, Path(session_dir))  # opencode spawns only; verify (no session_dir) keeps ambient XDG
    return env

def spawn_opencode(cfg, repo_path, model, agent, session_id, prompt, timeout, lane_kind="build", tag=None, session_dir=None):
    argv = [cfg["lanes"]["opencode_bin"], "run", "--standalone"]
    if agent: argv += ["--agent", agent]
    if model: argv += ["-m", model]
    argv.append("--auto")
    if session_id: argv += ["--session", session_id]
    argv.append(prompt)
    env = _spawn_env(tag, lane_kind, session_dir); tag = env["SABO_RUN_ID"]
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

def tree_digest(repo):
    # Bash parity: untracked contents hashed too, so appends to pre-existing untracked files change the digest.
    h = hashlib.sha256(git_out(repo, "rev-parse", "HEAD").encode())
    h.update(git(repo, "diff", "--binary", "HEAD").stdout.encode(errors="replace"))
    h.update(git(repo, "status", "--porcelain").stdout.encode(errors="replace"))
    res = git(repo, "ls-files", "--others", "--exclude-standard", "-z")
    if res.returncode == 0:
        for rel in sorted(p for p in res.stdout.split("\0") if p):
            h.update(b"\0" + rel.encode(errors="replace") + b"\0")
            pth = Path(repo) / rel
            try:
                if pth.is_symlink(): h.update(os.readlink(pth).encode(errors="replace"))
                else:
                    size = pth.stat().st_size
                    with pth.open("rb") as fh:
                        h.update(fh.read(UNTRACKED_CAP_BYTES))
                    h.update(f"<size={size}>".encode())
            except OSError:
                h.update(b"<unreadable>")
    return h.hexdigest()

def provider_match(stderr_text):
    tail = "\n".join((stderr_text or "").splitlines()[-50:])
    return bool(PROVIDER_RE.search(tail))

def resolve_gitleaks(cfg):
    val = cfg["lanes"].get("gitleaks_bin") or "gitleaks"
    if "/" in val: return val if Path(val).exists() else None
    return shutil.which(val)

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbe4904"

def secret_name_match(path):
    for seg in path.split("/"):
        s = seg.lower()
        if s == "id_rsa.pub": continue
        if s == ".env" or s.startswith(".env."):
            if s.endswith((".example", ".sample", ".template")): continue
            return True
        if s in (".envrc", ".netrc"): return True
        if s.endswith((".pem", ".key", ".p12", ".pfx")) or s.startswith(("id_rsa", "id_ed25519")): return True
    return False

def junk_name_match(path):
    return any(seg.lower() in JUNK_SEGMENTS for seg in path.split("/"))

def parse_name_status_z(text):
    parts = text.split("\0")
    out = []
    i = 0
    while i < len(parts):
        status = parts[i]
        i += 1
        if not status: continue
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
    res = git(repo, "diff", "--cached", "--name-status", "-z")
    if res.returncode != 0: raise Fail("git diff --cached --name-status failed")
    secret, junk = [], []
    for status, path in parse_name_status_z(res.stdout):
        if not path or status == "D": continue
        if secret_name_match(path): secret.append(path)
        if status[0] in "ARC" and junk_name_match(path): junk.append(path)
    if secret:
        git(repo, "reset", "-q")
        raise Fail(f"credential-blocked path(s) by name: {' '.join(secret)}; unstaged, no commit")
    if junk:
        git(repo, "reset", "-q")
        raise Fail(f"BLOCKED-JUNK-PATH path(s) by name: {' '.join(junk)}; unstaged, no commit")

def resolve_scan_base(repo, branch):
    recorded = git_out(repo, "config", "--get", f"branch.{branch}.opencodeBase")
    if recorded:
        if has_ref(repo, f"refs/remotes/origin/{recorded}"): return f"origin/{recorded}"
        if has_ref(repo, f"{recorded}^{{commit}}"): return recorded
    upstream = git_out(repo, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}")
    if upstream: return upstream
    if has_ref(repo, f"refs/remotes/origin/{branch}"): return f"origin/{branch}"
    head_ref = git_out(repo, "symbolic-ref", "refs/remotes/origin/HEAD")
    if head_ref and has_ref(repo, head_ref): return head_ref
    return EMPTY_TREE

def brief_secrets_scan(cfg, repo, branch, diff_u0):
    checker = Path(__file__).resolve().parent / "check-brief-secrets.sh"
    if not checker.exists(): raise Fail(f"missing sibling credential checker: {checker}")
    base = resolve_scan_base(repo, branch)
    with tempfile.TemporaryDirectory(prefix="sabo-exc-") as td:
        exc = Path(td) / "exceptions.tsv"
        exc.write_text("")
        exc_ref = f"{base}:scripts/secret-exceptions.tsv"
        if base != EMPTY_TREE and git(repo, "cat-file", "-e", exc_ref).returncode == 0:
            shown = git(repo, "show", f"{base}:scripts/secret-exceptions.tsv")
            if shown.returncode != 0: raise Fail(f"git show {base}:scripts/secret-exceptions.tsv failed")
            exc.write_text(shown.stdout)
        per_file, cur, in_hunk = {}, None, False
        for line in diff_u0.splitlines():
            if line.startswith("diff --git "):
                cur, in_hunk = None, False
            elif not in_hunk and line.startswith("+++ "):
                cur = None if line[4:] == "/dev/null" else line[4:].removeprefix("b/")
                if cur: per_file.setdefault(cur, [])
            elif line.startswith("@@"):
                in_hunk = True
            elif in_hunk and line.startswith("+") and cur:
                per_file.setdefault(cur, []).append(line[1:])
        for path, added in per_file.items():
            if not added: continue
            res = run_cmd(["bash", str(checker), "--exceptions", str(exc), "--label", path],
                          input_text="\n".join(added) + "\n")
            if res.returncode != 0: raise Fail(f"credential scan blocked (check-brief-secrets rc={res.returncode} file={path}): {(res.stderr or '').strip()[:200]}")

def gitleaks_detect_scan(cfg, diff_text, label):
    gl = resolve_gitleaks(cfg)
    if not gl: raise Fail(f"credential scan blocked ({label}): gitleaks not on PATH; scanner required (install pinned gitleaks or set lanes.gitleaks_bin in sabo.toml)")
    help_res = run_cmd([gl, "detect", "--help"])
    help_text = (help_res.stdout or "") + (help_res.stderr or "")
    flags = []
    if "--no-git" in help_text: flags.append("--no-git")
    if "--redact" in help_text: flags.append("--redact")
    with tempfile.TemporaryDirectory(prefix="sabo-scan-") as td:
        patch = Path(td) / "diff.patch"
        patch.write_text(diff_text, encoding="utf-8", errors="replace")
        res = run_cmd([gl, "detect", "--source", str(patch), *flags])
    if res.returncode != 0: raise Fail(f"credential scan blocked ({label}): gitleaks rc={res.returncode} {(res.stderr or res.stdout or '').strip()[:300]}")

def gitleaks_range_scan(cfg, repo, branch):
    base = resolve_scan_base(repo, branch)
    rng = f"{base}..HEAD"
    if not git_out(repo, "rev-list", "-n", "1", rng): return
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
    git(repo, "add", "-A", check=True)
    if platform: git(repo, "reset", "-q", "--", "ATTENTION.md", "RISK-LOG.md")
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
    if head == empty_at: raise Fail(f"empty patch: no changes on {branch} for ticket {ticket}")
    return head

def c2_precheck(repo, branch, pre_head):
    cur_branch = git_out(repo, "branch", "--show-current")
    cur_head = git_out(repo, "rev-parse", "HEAD")
    if not pre_head or not cur_head or cur_head == pre_head: return
    if cur_branch != branch: raise Fail(f"work stranded: HEAD {cur_head} on '{cur_branch}' != pre-spawn {pre_head} on {branch}")
    if not is_ancestor(repo, pre_head, cur_head): raise Fail(f"HEAD {cur_head} is not descended from pre-spawn {pre_head} (rewritten history)")
    git(repo, "reset", "--soft", pre_head, check=True)

def attach_branch(repo, branch, platform=False, base_override="", net_timeout=120):
    has_origin = git(repo, "remote", "get-url", "origin").returncode == 0
    recorded = git_out(repo, "config", "--get", f"branch.{branch}.opencodeBase")
    override = (base_override or "").strip().removeprefix("refs/remotes/origin/").removeprefix("refs/heads/").removeprefix("origin/")
    if has_origin:
        net_timeout = _timeout_seconds(net_timeout, "net_timeout_seconds", 120)
        res = git(repo, "remote", "set-head", "origin", "--auto", timeout=net_timeout)
        if res.returncode == 124: raise Fail(f"set-head timed out after {net_timeout}s in {repo}")
        for delay in (0, 2, 4):  # C8: retry only the fetch (3 attempts, 2s/4s backoff), not whole attach; a timeout is terminal (C7)
            if delay: time.sleep(delay)
            res = git(repo, "fetch", "--prune", "origin", timeout=net_timeout)
            if res.returncode in (0, 124): break
        if res.returncode != 0:
            if res.returncode == 124: raise Fail(f"fetch timed out after {net_timeout}s in {repo}; sync before dispatch")
            raise Fail(f"fetch failed in {repo} after 3 attempts ({(res.stderr or '').strip()[:300]}); sync before dispatch")
        head_ref = git_out(repo, "symbolic-ref", "--quiet", "refs/remotes/origin/HEAD")
        if override: base_name = override
        elif head_ref:
            base_name = head_ref.removeprefix("refs/remotes/origin/")
        elif has_ref(repo, "refs/remotes/origin/dev"):
            base_name = "dev"
        else:
            base_name = "main"
        base_ref = f"refs/remotes/origin/{base_name}"
        if not has_ref(repo, base_ref): raise Fail(f"base branch {base_override or base_ref} does not exist (origin/HEAD={head_ref or 'unknown'})")
    else:
        if override: base_name = override
        elif recorded and has_ref(repo, f"refs/heads/{recorded}"):
            base_name = recorded
        else:
            base_name = ""
            for cand in ("dev", "main", "master"):
                if has_ref(repo, f"refs/heads/{cand}"):
                    base_name = cand
                    break
        if not base_name:
            cur = git_out(repo, "branch", "--show-current"); base_name = cur if cur and not cur.startswith("opencode/") else "main"
        base_ref = f"refs/heads/{base_name}"
        if not has_ref(repo, base_ref): raise Fail(f"local-only repo (no origin): base branch {base_override or base_name} does not exist")
    if recorded and recorded != base_name: raise Fail(f"recorded base {recorded} != current base {base_name} on {branch}; merge base and rerun")
    if effective_dirty(repo, platform).strip(): raise Fail(f"dirty tree in {repo}; refusing dispatch on a dirty checkout")
    local_sha = git_out(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}^{{commit}}"); origin_sha = ""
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
    if not recorded: git(repo, "config", f"branch.{branch}.opencodeBase", base_name)
    base_sha = git_out(repo, "rev-parse", base_ref); pre_head = git_out(repo, "rev-parse", "HEAD"); merge_base_sha = git_out(repo, "merge-base", base_ref, "HEAD") or base_sha
    return base_name, base_sha, pre_head, has_origin, merge_base_sha

def remote_branch_sha(repo, branch, timeout=120):
    timeout = _timeout_seconds(timeout, "net_timeout_seconds", 120)
    res = git(repo, "ls-remote", "origin", f"refs/heads/{branch}", timeout=timeout)
    if res.returncode == 124: raise Fail(f"ls-remote timed out after {timeout}s in {repo}")
    return "" if res.returncode != 0 or not res.stdout.strip() else res.stdout.split()[0]

def notify(cfg, task_row, state):
    url = cfg["worker"].get("notify_url") or ""
    if not url: return
    payload = json.dumps({"task": task_row["id"], "repo": task_row["repo"], "state": state, "verify": task_row["verify"], "review": task_row["review"], "pushed": task_row["pushed_sha"], "pr": task_row["pr_url"]}).encode()
    try:
        req = urllib.request.Request(url, data=payload, headers={"Content-Type": "application/json"})
        urllib.request.urlopen(req, timeout=5).close()
    except Exception:
        pass  # fire-and-forget: notify failure never changes task state

def _tree_bytes(root):
    total = 0
    if not root.is_dir(): return 0
    for p in root.rglob("*"):
        try:
            if p.is_file() and not p.is_symlink(): total += p.stat().st_size
        except OSError: pass
    return total

def _active_sessions(conn):
    marks = ",".join("?" for _ in ACTIVE_STATES)
    return [r["session_id"] for r in conn.execute(f"SELECT session_id FROM tasks WHERE state IN ({marks})", ACTIVE_STATES).fetchall() if r["session_id"]]

def gc_sessions(state_dir, max_bytes=None, active=()):
    root = state_dir / "sessions"; cutoff = time.time() - 7 * 86400
    max_bytes = STATE_MAX_DEFAULT if max_bytes is None else int(max_bytes); active = tuple(active or ())
    def cands():
        if not root.is_dir(): return []
        out = []
        for child in root.iterdir():
            if not child.is_dir() or child.is_symlink() or child.name == "quarantine" or (child / "quarantine").exists(): continue
            if any(child.name == sid or child.name.startswith(sid + "_") for sid in active): continue
            try:
                newest = child.stat().st_mtime
                for p in child.rglob("*"): newest = max(newest, p.stat().st_mtime)
            except OSError: continue
            out.append((newest, child))
        return sorted(out)
    for newest, child in cands():
        if newest < cutoff: shutil.rmtree(child, ignore_errors=True)
    soft = max_bytes * 4 // 5; size = _tree_bytes(state_dir)
    if size >= soft:
        for _newest, child in cands():  # oldest-first beyond 7-day rule until under 80%
            if size < soft: break
            shutil.rmtree(child, ignore_errors=True); size = _tree_bytes(state_dir)
    return size, size >= max_bytes

def recover_interrupted(conn, cfg=None, config_path=None):
    marks = ",".join("?" for _ in ACTIVE_STATES)
    rows = conn.execute(f"SELECT * FROM tasks WHERE state IN ({marks})", ACTIVE_STATES).fetchall()
    for row in rows:
        pid, pstart, alive = row["pid"], row["pid_start"], False
        if pid and pid != os.getpid():
            # hidepid/unreadable stat: conservative alive (legacy EPERM semantics)
            if pstart is not None:
                cur = pid_start_time(pid); alive = _pid_probe(pid) if cur is None else cur == pstart
            else: alive = _pid_probe(pid)  # legacy pid-only rows keep old kill(pid, 0) behaviour
        if alive: continue
        open_runs = conn.execute("SELECT id, evidence_json FROM runs WHERE task_id = ? AND ended_at IS NULL", (row["id"],)).fetchall()
        for run in open_runs: kill_tagged_leftovers(json.loads(run["evidence_json"] or "{}").get("run_tag") or "")
        ev = {}
        if cfg is not None and config_path is not None:
            try:
                ex = Executor(cfg, config_path, conn, dict(row))
                if effective_dirty(ex.repo, ex.is_platform).strip(): ex._preserve_dirty(ev)
            except Exception: pass  # preserve best-effort here via shared preserve_dirty; still mark interrupted
        if not cas(conn, row["id"], ACTIVE_STATES, "interrupted", pid=None, pid_start=None): continue
        for run in open_runs:
            run_ev = {**json.loads(run["evidence_json"] or "{}"), **ev, "interrupted": True}
            conn.execute("UPDATE runs SET ended_at = ?, rc = -1, evidence_json = ? WHERE id = ?", (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), json.dumps(run_ev), run["id"]))
        conn.commit()
def gh_pr_list_url(cfg, repo, branch):
    timeout = _worker_timeout(cfg, "net_timeout_seconds", 120); res = run_cmd([(cfg.get("lanes") or {}).get("gh_bin") or "gh", "pr", "list", "--head", branch, "--state", "open", "--json", "url", "--limit", "1"], cwd=repo, timeout=timeout, env=dict(os.environ))  # gh paths KEEP GH_TOKEN
    if res.returncode == 124: raise Fail(f"gh pr list timed out after {timeout}s")
    m = re.search(r"https?://[^\s\"',}\]]+", res.stdout or "") if res.returncode == 0 else None; return m.group(0) if m else ""
def _dirty_entries(repo):
    res = git(repo, "status", "--porcelain", "-z", "--untracked-files=all"); toks, out, i = (res.stdout.split("\0") if res.returncode == 0 else []), [], 0
    while i < len(toks):
        entry = toks[i]; i += 1
        if len(entry) < 4: continue
        xy, path = entry[:2], entry[3:]
        if xy[0] in "RC" and i < len(toks): i += 1  # rename/copy orig token, ungated
        out.append((xy, path))
    return out
def _shred(path):
    try:
        size, done = path.stat().st_size, 0
        with path.open("r+b") as fh:
            while done < size:
                n = fh.write(b"\0" * min(65536, size - done)); done += n or 65536
            fh.flush(); os.fsync(fh.fileno())
    except OSError: pass
def _qmove(src, dst):  # D2: same-fs rename; EXDEV copy(0600)+verify+shred source
    dst.parent.mkdir(parents=True, exist_ok=True); os.chmod(dst.parent, 0o700)
    try: os.replace(src, dst)
    except OSError as exc:
        if exc.errno != errno.EXDEV: raise
        if src.is_dir() and not src.is_symlink():
            shutil.copytree(src, dst)
            for p in src.rglob("*"):
                if p.is_file() and not p.is_symlink():
                    if (dst / p.relative_to(src)).stat().st_size != p.stat().st_size: raise Fail(f"quarantine copy verify failed for {src}")
                    _shred(p)
            shutil.rmtree(src)
        elif src.is_symlink(): dst.symlink_to(os.readlink(src)); src.unlink()
        else:
            with src.open("rb") as fi, os.fdopen(os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as fo: shutil.copyfileobj(fi, fo)
            if dst.stat().st_size != src.stat().st_size:
                dst.unlink(missing_ok=True); raise Fail(f"quarantine copy verify failed for {src}")
            _shred(src); src.unlink()
    if dst.is_dir() and not dst.is_symlink():
        os.chmod(dst, 0o700)
        for p in dst.rglob("*"):
            if not p.is_symlink(): os.chmod(p, 0o700 if p.is_dir() else 0o600)
    elif dst.is_file() and not dst.is_symlink(): os.chmod(dst, 0o600)
def preserve_dirty(cfg, repo, state_dir, ticket, branch, is_platform, ev):  # shared finalize+recovery (D2)
    repo, excl = Path(repo), ([":!ATTENTION.md", ":!RISK-LOG.md"] if is_platform else [])
    secrets = [p for xy, p in _dirty_entries(repo) if xy not in (" D", "D ") and secret_name_match(p) and ((repo / p).exists() or (repo / p).is_symlink())]
    if secrets:  # move secret-named FIRST, before any content scan of the rest
        qdir = Path(state_dir) / "runs" / str(ticket) / "quarantine"; qdir.mkdir(parents=True, exist_ok=True); os.chmod(qdir, 0o700)
        moved = [_qmove(repo / rel, qdir / rel) or rel for rel in secrets]
        ev["quarantined"], ev["quarantine_dir"], ev["quarantine"] = moved, str(qdir), str(qdir)
    junk_hit = next((p for xy, p in _dirty_entries(repo) if xy not in (" D", "D ") and ("?" in xy or "A" in xy or "R" in xy or "C" in xy) and junk_name_match(p)), "")
    git(repo, *(["add", "-N", "-A"] + (["--"] + excl if excl else [])))
    diff_u0 = git(repo, "diff", "HEAD", "--text", "-U0", "--no-color", "--no-ext-diff", "--no-textconv").stdout
    try:
        brief_secrets_scan(cfg, repo, branch, diff_u0)
        full_diff = git(repo, "diff", "HEAD", "--text").stdout
        gitleaks_detect_scan(cfg, full_diff, "finalize dirty diff")
    except Fail as exc:  # remainder credential hit: as today, no patch, remainder left dirty
        git(repo, "reset", "-q"); ev["quarantine"] = f"scan-blocked: {exc}"; return
    if junk_hit:  # patch evidence only; fall through to stash (never reset --hard/clean other work)
        patch_path = Path(state_dir) / "runs" / str(ticket) / "blocked.patch"; patch_path.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(patch_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600); os.write(fd, (full_diff or "").encode(errors="replace")); os.close(fd)
        ev["patch"], ev["junk_path"] = str(patch_path), junk_hit
    git(repo, "reset", "-q")
    if not [p for _xy, p in _dirty_entries(repo) if not (is_platform and p in PLATFORM_EXEMPT)]: return
    stash_args = ["stash", "push", "--include-untracked", "-m", f"sabo-runner-{ticket}"] + (["--"] + excl if excl else [])
    res = git(repo, *stash_args)
    if res.returncode == 0: ev["stash_ref"] = git_out(repo, "rev-parse", "stash@{0}") or "unknown"
    else: ev["stash_failed"] = (res.stderr or "").strip()[:200]
class Executor:
    def __init__(self, cfg, config_path, conn, task):
        self.cfg, self.conn = cfg, conn; self.task, self.repo = dict(task), Path(task["repo_path"])
        self.branch, self.session_id = task["branch"], task["session_id"]; self.ticket = str(task["id"])
        self.state_dir = state_db_path(cfg, config_path).parent; self.config_dir = Path(config_path).resolve().parent
        self.is_platform = self.repo.resolve() == self.config_dir; self.start_branch = self.base_name = ""
        self.run_timeout = _worker_timeout(cfg, "run_timeout_seconds", 3600); self.verify_timeout = _worker_timeout(cfg, "verify_timeout_seconds", 900)
        self.net_timeout = _worker_timeout(cfg, "net_timeout_seconds", 120); self.review_timeout = _worker_timeout(cfg, "review_timeout_seconds", 900); self.attached = False; self.spawned = False; self.review_round = 0; self.diff_truncated = False
    def spawn(self, lane_label, model, agent, prompt):
        prompt = trust_block().rstrip("\n") + "\n" + prompt
        lane_kind = "review" if lane_label.startswith("review") else "build"
        session_id = self.session_id
        if lane_kind == "review":
            self.review_round += 1
            session_id = f"{self.session_id}_review{self.review_round}_{uuid.uuid4().hex[:8]}"
        session_dir = self.state_dir / "sessions" / session_id  # D5: XDG root per spawn session (build ses_sabo_<tid>, review suffixed)
        ev = {"prompt": prompt[:2000], "session_id": session_id, "model": model, "agent": agent, "run_tag": (tag := uuid.uuid4().hex), "xdg_data_home": str(session_dir / "data"), "xdg_state_home": str(session_dir / "state"), "xdg_cache_home": str(session_dir / "cache"), "xdg_config_home": str(session_dir / "config")}  # journaled BEFORE spawn
        run_id = journal_start(self.conn, self.task["id"], lane_label, ev); self.spawned = True
        spawn_timeout = self.review_timeout if lane_kind == "review" else self.run_timeout  # D4: review timeout ONLY for review lane
        rc, out, err, tag = spawn_opencode(self.cfg, self.repo, model, agent, session_id, prompt, spawn_timeout, lane_kind=lane_kind, tag=tag, session_dir=session_dir)
        fb_ev = {}
        if rc != 0 and session_id and not _STOP.is_set() and re.search(r"session[ _-]?not[ _-]?found|no such session", (out or "") + (err or ""), re.IGNORECASE):
            fb_ev = {"session_fallback": True, "missing_session": session_id, "session_fallback_stderr": (err or "")[:500]}
            rc, out, err, tag = spawn_opencode(self.cfg, self.repo, model, agent, "", prompt, spawn_timeout, lane_kind=lane_kind, tag=tag, session_dir=session_dir)
            err = (err or "") + f"\n[sabo] missing-session fallback: retried once without --session (was {session_id})\n"
        journal_end(self.conn, run_id, rc, {**ev, **fb_ev, "stdout": out, "stderr": err, "run_tag": tag})
        if rc == 130 and _STOP.is_set():  # graceful stop: leave task active for F18 recovery
            raise InterruptedError("worker stopped by signal")
        return rc, out, err, run_id
    def run_verify(self, verify_cmd, pre_head):
        if not verify_cmd: return "none"
        turns = 0
        while True:
            run_id = journal_start(self.conn, self.task["id"], "verify",  # tag journaled BEFORE spawn
                                   {"cmd": verify_cmd, "turn": turns, "run_tag": (tag := uuid.uuid4().hex)})
            venv = _spawn_env(tag)  # C6: same builder as agent spawn (GH_TOKEN stripped, SABO_RUN_ID kept)
            res = run_cmd(["bash", "-c", verify_cmd], cwd=self.repo, timeout=self.verify_timeout, env=venv)
            journal_end(self.conn, run_id, res.returncode,
                        {"cmd": verify_cmd, "turn": turns, "run_tag": tag, "stdout": res.stdout, "stderr": res.stderr})
            if res.returncode == 0: return "pass"
            if turns >= 2: return "fail"
            c2_precheck(self.repo, self.branch, pre_head)
            tail = "\n".join((res.stdout + res.stderr).splitlines()[-100:])
            turns += 1
            prompt = (f"[repair turn {turns} for ticket {self.ticket}] The repo verify command failed. "
                      f"Fix the failures and stop. Original task context is earlier in this session.\n"
                      f"Verify failure tail (last 100 lines):\n{tail}")
            rc, _out, _err, _rid = self.spawn("build", self.cfg["lanes"].get("build", ""), "build", prompt)
            if rc != 0: return "fail"
            c2_precheck(self.repo, self.branch, pre_head)
    def review_once(self, merge_base_sha, bound_head):
        head_before = bound_head  # bound to pushed head; never uncommitted/unpushed work
        rng = f"{merge_base_sha}..{head_before}"
        diff = git(self.repo, "diff", rng).stdout if head_before else ""
        files = git(self.repo, "diff", "--name-only", rng).stdout if head_before else ""
        trunc = ""
        if len(diff.encode(errors="replace")) > DIFF_CAP_BYTES:
            diff = diff.encode(errors="replace")[:DIFF_CAP_BYTES].decode(errors="replace")
            trunc = "\n[diff truncated at 61440 bytes]\n"; self.diff_truncated = True
        prompt = (f"Review ticket {self.ticket} on branch {self.branch} at head {head_before}.\n"
                  f"Scope: {self.task['repo']}\nChanged files:\n{files}{trunc}\nDiff:\n{diff}\n"
                  "End with exactly one verdict line as the last non-empty line:\n"
                  "SABO_RESULT status=approved\nor\nSABO_RESULT status=rejected")
        pre_digest = tree_digest(self.repo)
        rc, out, _err, run_id = self.spawn("review", self.cfg["lanes"].get("review", ""), "plan", prompt)
        mutated = tree_digest(self.repo) != pre_digest
        last = next((ln.rstrip("\r\n") for ln in reversed(out.splitlines()) if ln.strip()), "")
        verdict = "unverified"
        if last == "SABO_RESULT status=approved": verdict = "approved"
        elif last == "SABO_RESULT status=rejected": verdict = "rejected"
        head_after = git_out(self.repo, "rev-parse", "HEAD")
        if rc != 0 or head_after != head_before or mutated: verdict = "unverified"
        merge_evidence(self.conn, run_id, verdict=verdict, bound_head=head_before, integrity="mutated" if mutated else "ok", diff_truncated=bool(trunc))
        findings = "\n".join(ln for ln in out.splitlines() if not ln.strip().startswith("SABO_"))
        return verdict, findings[-4000:]
    def try_provider_fallback(self, rc, stderr, pre_head):
        model_fb = self.cfg["lanes"].get("build_fallback", "")
        if not model_fb or rc == 0 or not provider_match(stderr): return None
        if git_out(self.repo, "rev-parse", "HEAD") != pre_head: return None  # agent commits produced: business outcome, never fallback
        stash_ref = ""
        if dirty_text(self.repo).strip():
            stash_args = ["stash", "push", "--include-untracked", "-m", f"sabo fallback ticket={self.ticket}"]
            if self.is_platform:
                stash_args += ["--", ":!ATTENTION.md", ":!RISK-LOG.md"]
            res = git(self.repo, *stash_args)
            if res.returncode != 0: raise Fail(f"provider-fallback stash failed for {self.ticket}; partial work preserved dirty")
            stash_ref = git_out(self.repo, "rev-parse", "stash@{0}")
            git(self.repo, "checkout", "-q", self.branch)
            res = git(self.repo, "stash", "apply", stash_ref)
            if res.returncode != 0: raise Fail(f"provider-fallback stash apply failed for {self.ticket}; stash {stash_ref} preserved")
            git(self.repo, "stash", "drop", stash_ref)
        rc2, out2, err2, fb_run = self.spawn("build-fallback", model_fb, "build",
                                                   f"Provider-fallback retry for ticket {self.ticket} "
                                                   "(original build failed with a provider/transport signature; "
                                                   "partial work preserved on this branch). Original task is in "
                                                   f"this session context.\n{self.task['task']}",
                                                   )
        merge_evidence(self.conn, fb_run, fallback_model=model_fb, stash=stash_ref or "none",
                       signature="provider-transport")
        if rc2 != 0: raise Fail(f"provider fallback failed rc={rc2} for {self.ticket}")
        return rc2, out2, err2
    def finalize_cleanup(self):  # F04
        ev = {}
        run_id = None
        try:
            run_id = journal_start(self.conn, self.task["id"], "finalize", {"phase": "cleanup"})
        except Exception as exc:  # journal failure never aborts filesystem cleanup
            ev["journal_error"] = repr(exc)
            try: _persist_journal_failure(self.conn, self.task["id"], None)
            except Exception: pass
            print(f"sabo finalize: journal_start failed ({exc!r}); cleanup still runs", file=sys.stderr, flush=True)
        try:
            cur = git_out(self.repo, "branch", "--show-current")
            sb = self.start_branch
            restore = sb if sb and not sb.startswith("opencode/") else self.base_name
            took = self.attached or self.spawned or (  # checkout ever taken?
                cur == self.branch and self.start_branch and self.start_branch != self.branch)
            if took and effective_dirty(self.repo, self.is_platform).strip(): self._preserve_dirty(ev)
            cur = git_out(self.repo, "branch", "--show-current")
            dirty_now = effective_dirty(self.repo, self.is_platform).strip()
            if took and restore and cur != restore and not dirty_now: ev["checkout_rc"] = git(self.repo, "checkout", "-q", restore).returncode
            ev["branch_after"] = git_out(self.repo, "branch", "--show-current")
            ev["clean"] = not dirty_now
        except Exception as exc:  # cleanup must never mask the outcome
            ev["cleanup_error"] = repr(exc)
        try:
            ev["sweep"] = self._sweep_session_logs()
        except Exception as exc:
            ev["sweep"] = f"failed: {exc}"
        try:
            if run_id is not None: journal_end(self.conn, run_id, 0, ev)
        except Exception as exc:
            print(f"sabo finalize: journal_end failed ({exc!r}); filesystem cleanup completed", file=sys.stderr, flush=True)
            ev["journal_error"] = repr(exc)
            try: _persist_journal_failure(self.conn, self.task["id"], run_id)
            except Exception: pass
        return ev
    def _sweep_session_logs(self):  # D5: text redacted in place; binary XDG db artifacts deleted (never leave raw); symlinks (auth.json) skipped
        sess_root = self.state_dir / "sessions"
        roots = [sess_root / self.session_id] + (sorted(sess_root.glob(self.session_id + "_review*")) if sess_root.is_dir() else [])
        if not any(r.is_dir() for r in roots):
            return "no-session-dir"
        quarantined = 0
        for root in roots:
            if not root.is_dir(): continue
            for p in sorted(root.rglob("*")):
                if not p.is_file() or p.is_symlink(): continue
                if p.suffix == ".db" or p.name.endswith(("-wal", "-shm", "-journal")):
                    p.unlink(missing_ok=True); quarantined += 1; continue
                if p.suffix not in (".txt", ".md", ".jsonl", ".log", ".json"): continue
                try:
                    new = redact_text(p.read_text(encoding="utf-8", errors="replace"))
                except Exception:  # fail-closed: never leave raw session text; delete it
                    p.unlink(missing_ok=True); quarantined += 1; continue
                tmp = p.with_name(p.name + ".tmp")
                tmp.write_text(new, encoding="utf-8"); tmp.replace(p)
        return f"ok quarantined-deleted={quarantined}" if quarantined else "ok"
    def _preserve_dirty(self, ev):  # delegate: shared helper also used by recovery
        preserve_dirty(self.cfg, self.repo, self.state_dir, self.ticket, self.branch, self.is_platform, ev)
    def execute(self):
        tid = self.task["id"]  # already claimed queued->running by execute_task
        try:
            self.start_branch = git_out(self.repo, "branch", "--show-current")
            session_dir = self.state_dir / "sessions" / self.session_id; session_dir.mkdir(parents=True, exist_ok=True); os.chmod(session_dir, 0o700); (session_dir / "session-created").touch(exist_ok=True)
            base_name, base_sha, pre_head, has_origin, merge_base_sha = attach_branch(
                self.repo, self.branch, platform=self.is_platform, base_override=self.task.get("base_override") or "", net_timeout=self.net_timeout)
            self.base_name = base_name
            self.attached = True
            self.task["base"] = base_name
            verify_cmd = self.task.get("verify_cmd") or ""
            cas(self.conn, tid, {"running"}, "verifying")
            rc, out, err, _rid = self.spawn("build", self.cfg["lanes"].get("build", ""), "build", self.task["task"])
            if rc != 0:
                fb = self.try_provider_fallback(rc, err, pre_head)
                if fb is None:
                    raise Fail(f"build spawn failed rc={rc} for ticket {self.ticket}")
                rc, out, err = fb
            c2_precheck(self.repo, self.branch, pre_head)
            verdict_v = self.run_verify(verify_cmd, pre_head)  # D1: "none" delivers like pass, terminal unverified
            if verdict_v == "fail":
                cas(self.conn, tid, {"verifying", "running"}, "failed", verify="fail")
                self.finish_notify("failed")
                return
            no_review = bool(self.task.get("no_review"))
            message = f"sabo({self.ticket}): {self.task['task'].splitlines()[0][:72]}"
            # commit+push BEFORE review (scanner/path gates + remote==local in commit_push)
            cas(self.conn, tid, {"verifying", "running"}, "pushing", verify=verdict_v)
            head = self.commit_push(message, merge_base_sha, has_origin)
            pre_head = head
            review_state = "skipped"
            if not no_review:
                cas(self.conn, tid, {"pushing"}, "reviewing")
                rounds = 0
                while True:
                    verdict, findings = self.review_once(merge_base_sha, head)
                    rounds += 1
                    if verdict == "approved":
                        review_state = "approved"; break
                    if verdict == "unverified":
                        cas(self.conn, tid, {"reviewing"}, "failed", review="unverified")
                        self.finish_notify("failed")
                        return
                    if rounds > 2:  # initial + max 2 repair rounds
                        cas(self.conn, tid, {"reviewing"}, "failed", review="rejected")
                        self.finish_notify("failed")
                        return
                    rc_r, _o, _e, _r = self.spawn(
                        "build", self.cfg["lanes"].get("build", ""), "build",
                        f"Review repair round {rounds} for ticket {self.ticket}. Address every finding below, "
                        f"then stop.\n\nFindings:\n{findings}\n\nOriginal task context is earlier in this session.")
                    if rc_r != 0: raise Fail(f"review repair build failed rc={rc_r} for {self.ticket}")
                    c2_precheck(self.repo, self.branch, pre_head)
                    if self.run_verify(verify_cmd, pre_head) not in ("pass", "none"):  # D1 guard: none is pass-through
                        cas(self.conn, tid, {"reviewing"}, "failed", verify="fail")
                        self.finish_notify("failed")
                        return
                    cas(self.conn, tid, {"reviewing"}, "pushing")
                    head = self.commit_push(message, merge_base_sha, has_origin)
                    pre_head = head
                    cas(self.conn, tid, {"pushing"}, "reviewing")
            cas(self.conn, tid, {"reviewing", "pushing"}, "pushing", review=review_state)
            self.create_pr(base_name, has_origin, head, review_state, verdict_v)
        finally:
            self.finalize_cleanup()
    def commit_push(self, message, empty_at, has_origin):
        head = commit_local(self.cfg, self.repo, self.branch, self.ticket, message,
                            empty_at, platform=self.is_platform)
        if has_origin:
            gitleaks_range_scan(self.cfg, self.repo, self.branch)
            res = git(self.repo, "push", "origin", self.branch, timeout=self.net_timeout)
            if res.returncode == 124: raise Fail(f"push timed out after {self.net_timeout}s for {self.ticket}")
            if res.returncode != 0: raise Fail(f"push failed for {self.ticket}: {(res.stderr or '').strip()[:300]}")
            remote = remote_branch_sha(self.repo, self.branch, timeout=self.net_timeout)
            if remote != head: raise Fail(f"push guarantee violated: remote {remote or 'unknown'} != local {head}")
        cas(self.conn, self.task["id"], {"pushing"}, "pushing", pushed_sha=head)
        return head
    def create_pr(self, base_name, has_origin, head, review_state, verify_verdict="pass"):
        tid = self.task["id"]; term = "unverified" if verify_verdict == "none" else "done"  # D1: none never done
        if not has_origin:
            cas(self.conn, tid, {"pushing"}, term, pushed_sha=head, pr_url="")
            merge_evidence(self.conn, self.last_run_id(), local_only=1)
            self.finish_notify(term); return
        gh = self.cfg["lanes"].get("gh_bin") or "gh"
        res = run_cmd([gh, "pr", "create", "--head", self.branch, "--base", base_name,
                       "--title", f"sabo({self.ticket}): {self.task['task'].splitlines()[0][:72]}",
                       "--body", f"sabo task {self.ticket} verify={verify_verdict} review={review_state} pushed={head}" + (" diff_truncated=true" if self.diff_truncated else "")],
                      cwd=self.repo, timeout=self.net_timeout, env=dict(os.environ))  # gh paths KEEP GH_TOKEN
        if res.returncode == 124: raise Fail(f"gh pr create timed out after {self.net_timeout}s for {self.ticket}")
        url = next((ln.strip() for ln in (res.stdout or "").splitlines() if ln.strip().startswith("http")), "")
        if res.returncode != 0 or not url:
            found = gh_pr_list_url(self.cfg, self.repo, self.branch)
            if found:  # PR already exists for this branch (e.g. retry of done): reuse it
                cas(self.conn, tid, {"pushing"}, term, pushed_sha=head, pr_url=found)
                self.finish_notify(term); return
            cas(self.conn, tid, {"pushing"}, "pushed_no_pr", pushed_sha=head, pr_url=self.task.get("pr_url") or "")  # known URL never blanked
            merge_evidence(self.conn, self.last_run_id(), local_only=0, pushed_no_pr=1)
            self.finish_notify("pushed_no_pr"); return
        cas(self.conn, tid, {"pushing"}, term, pushed_sha=head, pr_url=url)
        self.finish_notify(term)
    def last_run_id(self):
        row = self.conn.execute("SELECT MAX(id) AS m FROM runs WHERE task_id = ?", (self.task["id"],)).fetchone()
        return row["m"] if row and row["m"] else 0
    def finish_notify(self, state):
        row = self.conn.execute("SELECT * FROM tasks WHERE id = ?", (self.task["id"],)).fetchone()
        if row: notify(self.cfg, row, state)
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
    run_id = journal_start(conn, task_id, "build", {"error": reason, "setup": True})
    journal_end(conn, run_id, 1, {"error": reason, "setup": True})
    marks = ",".join("?" for _ in ACTIVE_STATES)
    conn.execute(f"UPDATE tasks SET state = 'failed', fail_streak = COALESCE(fail_streak, 0) + 1, updated = ? WHERE id = ? AND (state = 'queued' OR (state IN ({marks}) AND pid = ?))",
                 (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), task_id, *ACTIVE_STATES, os.getpid()))
    conn.commit()

def execute_task(cfg, config_path, db_path, task_id):
    conn = connect(db_path)
    try:
        row = conn.execute("SELECT * FROM tasks WHERE id = ?", (task_id,)).fetchone()
        if not row or row["state"] != "queued": return
        verify_cmd = base_override = ""
        for repo in cfg.get("repos", []):
            if repo.get("name") == row["repo"]:
                verify_cmd = repo.get("verify", "") or ""
                base_override = repo.get("base", "") or ""
                break
        task = dict(row)
        task["no_review"] = bool(row["no_review"]); task["verify_cmd"] = verify_cmd; task["base_override"] = base_override
        if not cas(conn, task_id, {"queued"}, "running", pid=os.getpid(), pid_start=pid_start_time(os.getpid())): return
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
    pp = Path(repo_path) / "pyproject.toml"
    if pp.exists() and "pytest" in pp.read_text(encoding="utf-8", errors="replace"):
        return "python3 -m pytest -q"
    return ""

def cmd_init(cfg, config_path, args):
    ws, force, dry, given = None, False, False, False
    i = 0
    while i < len(args):
        if args[i] == "--dir" and i + 1 < len(args):
            ws, given, i = Path(args[i + 1]), True, i + 2
        elif args[i] == "--force":
            force, i = True, i + 1
        elif args[i] == "--dry-run":
            dry, i = True, i + 1
        elif args[i] == "--non-interactive":
            i += 1
        else:
            print(f"sabo init: unknown arg {args[i]}", file=sys.stderr); return 2
    ws = (ws or Path.cwd()).resolve()
    if not ws.is_dir():
        print(f"sabo init: workspace dir not found: {ws}", file=sys.stderr); return 1
    dest = ws / "sabo.toml" if given else Path(config_path)
    if dest.resolve().parent != ws:
        dest = ws / "sabo.toml"
    if dest.exists() and not force and not dry:
        print(f"sabo init: refusing to overwrite existing {dest} (use --force)", file=sys.stderr); return 1
    repos = [{"name": c.name, "path": str(c.resolve()), "verify": detect_verify(c)}
             for c in sorted(ws.iterdir()) if c.is_dir() and not c.name.startswith(".") and c.name not in (".sabo", "scripts") and (c / ".git").exists()]
    print(f"Workspace: {ws}\nDetected service repos:")
    for r in repos:
        print(f"  {r['name']} verify={r['verify'] or '(none detected; set verify in sabo.toml)'}")
    if not repos:
        print("  (none)")
    if dry:
        print(f"Dry run: would write {dest} and create state DB; nothing written."); return 0
    new = load_config(dest)
    new.update(repos=repos, state_db=new.get("state_db") or ".sabo/state.db", workspace=_conf_slug(ws) or ws.name)
    write_toml(dest, new)
    connect(state_db_path(new, dest)).close()
    print(f"wrote {dest}\ncreated state DB at {state_db_path(new, dest)}")
    print("Next: set [lanes] models in sabo.toml, then `sabo add <repo>` / `sabo run <repo> \"<task>\"`; run `sabo doctor` if present.")
    return 0

def _repo_block_lines(repo):
    lines = ["[[repos]]\n", f"name = {toml_str(repo.get('name', ''))}\n", f"path = {toml_str(repo.get('path', ''))}\n", f"verify = {toml_str(repo.get('verify', ''))}\n"]
    if repo.get("base"): lines.append(f"base = {toml_str(repo['base'])}\n")
    return lines

def rewrite_repos(path, repo):  # C12: replace/insert ONLY this [[repos]] block; all other lines byte-identical, blocks keep place before tables
    lines = path.read_text(encoding="utf-8").splitlines(True) if path.exists() else []
    blocks, i = [], 0
    while i < len(lines):
        if not re.match(r"\s*\[\[\s*repos\s*\]\]", lines[i]):
            i += 1; continue
        j, name = i + 1, ""
        while j < len(lines) and not re.match(r"\s*\[", lines[j]):
            m = re.match(r'\s*name\s*=\s*"((?:[^"\\]|\\.)*)"', lines[j]) or re.match(r"\s*name\s*=\s*'([^']*)'", lines[j])
            if m and not name: name = m.group(1)
            j += 1
        blocks.append((i, j, name)); i = j
    new = _repo_block_lines(repo)
    target = next((b for b in blocks if b[2] == repo.get("name", "")), None)
    if target:  # managed keys only; comments/unknown keys in block byte-preserved
        s, e, _n = target; managed = {"name": repo.get("name", ""), "path": repo.get("path", ""), "verify": repo.get("verify", "")}
        if repo.get("base"): managed["base"] = repo["base"]
        handled = set()
        for k in range(s + 1, e):
            m = re.match(r"(\s*)(name|path|verify|base)(\s*=)", lines[k])
            if m and m.group(2) in managed and m.group(2) not in handled:
                lines[k] = f"{m.group(2)} = {toml_str(managed[m.group(2)])}\n"; handled.add(m.group(2))
        missing = [k for k in ("name", "path", "verify", "base") if k in managed and k not in handled]
        if missing:
            ni = next((k for k in range(s + 1, e) if re.match(r"\s*name\s*=", lines[k])), s + 1)
            lines[ni + 1:ni + 1] = [f"{k} = {toml_str(managed[k])}\n" for k in missing]
    elif blocks:
        e = blocks[-1][1]; sep = ["\n"] if e and lines[e - 1].strip() else []
        lines[e:e] = sep + new + (["\n"] if e < len(lines) else [])
    else:
        idx = next((k for k, ln in enumerate(lines) if re.match(r"\s*\[", ln)), len(lines))
        sep = ["\n"] if idx and lines[idx - 1].strip() else []
        lines[idx:idx] = sep + new + (["\n"] if idx < len(lines) else [])
    path.write_text("".join(lines), encoding="utf-8")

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
            timeout = _worker_timeout(cfg, "net_timeout_seconds", 120)
            res = run_cmd(["git", "clone", target, str(dest)], timeout=timeout)
            if res.returncode == 124:
                print(f"sabo add: clone timed out after {timeout}s", file=sys.stderr)
                shutil.rmtree(dest, ignore_errors=True); return 1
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
    kept_base = next((r.get("base", "") for r in cfg.get("repos", []) if r.get("name") == base_name), "")
    rewrite_repos(config_path, {"name": base_name, "path": repo_path, "verify": verify or "", **({"base": kept_base} if kept_base else {})})
    print(f"{base_name} {repo_path} verify={verify or ''}")
    return 0

BRIEF_MAX_BYTES = 100000

def brief_gate_error(text):
    if len(text.encode("utf-8", errors="replace")) > BRIEF_MAX_BYTES:
        return f"brief too long: exceeds BRIEF_MAX_BYTES={BRIEF_MAX_BYTES} bytes; shorten the brief and re-dispatch"
    checker = Path(__file__).resolve().parent / "check-brief-secrets.sh"
    if not checker.exists():
        return f"brief failed secret scan (fail-closed): missing checker {checker}"
    res = run_cmd(["bash", str(checker)], input_text=text)
    if res.returncode != 0:
        classes = list(dict.fromkeys(re.findall(r"pattern: ([A-Za-z0-9_]+)", (res.stderr or "") + (res.stdout or ""))))
        return f"brief failed secret scan (pattern: {', '.join(classes) or 'unknown'}); strip secrets before dispatch"
    return None

def _conf_slug(config_dir):
    conf = Path(config_dir) / "scripts" / "workspace.conf"
    if conf.is_file():
        vals = re.findall(r"^\s*#\s*WORKSPACE_SLUG\s*=\s*(\S+)",
                          conf.read_text(encoding="utf-8", errors="replace"), re.MULTILINE)
        if vals: return vals[-1].strip("\"'")
    return ""

def load_gh_agent_env(cfg, config_path):
    cdir = config_path.resolve().parent
    slug = cfg.get("workspace") or os.environ.get("WORKSPACE_SLUG") or _conf_slug(cdir) or cdir.name
    env_file = Path(os.environ.get("GH_AGENT_ENV") or Path.home() / ".config" / slug / "gh-agent.env")
    if not env_file.is_file(): return
    for lineno, raw in enumerate(env_file.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
        line = raw[:-1] if raw.endswith("\r") else raw
        if not line or line[0] in " \t#": continue
        if line.startswith("export "):
            line = line[7:]
        if "=" not in line:
            raise Fail(f"gh-agent env {env_file} line {lineno}: missing '=' (no key); refusing to start")
        key, val = line.split("=", 1)
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            raise Fail(f"gh-agent env {env_file} line {lineno}: invalid key '{key}'; refusing to start")
        if "$(" in val or "`" in val:
            raise Fail(f"gh-agent env {env_file} line {lineno}: key {key}: bad value; refusing to start")
        if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        os.environ[key] = val
    if not os.environ.get("GH_TOKEN"):
        raise Fail(f"gh-agent env {env_file}: GH_TOKEN empty or missing; refusing to start")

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
    gate_err = brief_gate_error(task_text)
    if gate_err:
        print(f"sabo run: {gate_err}", file=sys.stderr); return 2
    try:
        task_text = redact_text(task_text)
    except Fail as exc: print(f"sabo run: {exc}", file=sys.stderr); return 1
    conn = connect(state_db_path(cfg, config_path))
    ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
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
    task = conn.execute("SELECT * FROM tasks WHERE id = ?", (args[0],)).fetchone()
    if not task:
        conn.close()
        print(f"sabo log: unknown task {args[0]}", file=sys.stderr)
        return 2
    def safe(s):
        try:
            return redact_text(s)
        except Exception:
            return "[redaction failed]"
    print(f"task {task['id']} repo={task['repo']} state={task['state']} branch={task['branch']} "
          f"session={task['session_id']}")
    print(f"task: {safe(task['task'])}")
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
                print(safe(ev[key]) if isinstance(ev[key], str) else json.dumps(ev[key], indent=1))
    return 0

def cmd_retry(cfg, config_path, args):
    force = "--force" in args; args.pop(args.index("--force")) if force else None
    if not args:
        print('usage: sabo retry <id> [--force] ["extra instruction"]', file=sys.stderr)
        return 2
    conn = connect(state_db_path(cfg, config_path))
    task = conn.execute("SELECT * FROM tasks WHERE id = ?", (args[0],)).fetchone()
    if not task:
        conn.close()
        print(f"sabo retry: unknown task {args[0]}", file=sys.stderr)
        return 2
    if not force and (task["fail_streak"] or 0) >= 3:
        conn.close(); print(f"sabo retry: task {args[0]} fail_streak={task['fail_streak']} (>=3); "
                            "refusing without --force", file=sys.stderr); return 1
    extra = args[1] if len(args) > 1 else ""
    new_task = task["task"] + (f"\n[retry] {extra}" if extra else "\n[retry]")
    gate_err = brief_gate_error(new_task)
    if gate_err:
        conn.close()
        print(f"sabo retry: {gate_err}", file=sys.stderr); return 2
    try:
        new_task = redact_text(new_task)
    except Fail as exc: conn.close(); print(f"sabo retry: {exc}", file=sys.stderr); return 1
    marks = ",".join("?" for _ in RETRYABLE_STATES)
    cur = conn.execute(f"UPDATE tasks SET state = 'queued', {'fail_streak = 0, ' if force else ''}task = ?, "
                       f"updated = ? WHERE id = ? AND state IN ({marks})",
                       (new_task, time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), task["id"], *RETRYABLE_STATES))
    conn.commit(); ok = cur.rowcount == 1
    conn.close()
    if not ok:
        print(f"sabo retry: task {args[0]} not retryable from state {task['state']}", file=sys.stderr)
        return 1
    print(f"{args[0]} queued (retry, same branch/session)")
    return 0

def cmd_worker(cfg, config_path, args):
    try:
        load_gh_agent_env(cfg, config_path)
    except Fail as exc: print(f"sabo worker: {exc}", file=sys.stderr); return 1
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
        recover_interrupted(conn, cfg, config_path)
        active = _active_sessions(conn)
        conn.close()
        state_max = _worker_state_max(cfg)
        state_bytes, over_hard = gc_sessions(db_path.parent, state_max, active)
        if over_hard: print(f"sabo worker: storage ceiling hard-stop .sabo={state_bytes} >= state_max_bytes={state_max}; refusing new spawns", file=sys.stderr, flush=True)
        last_gc = time.monotonic(); failures = 0; poll = 5; ceiling_seen = set()
        while True:
            if _STOP.is_set():
                rc = 130
                break
            if time.monotonic() - last_gc >= 3600:  # hourly GC: 7-day + 80% soft-cap reap; computes .sabo size
                try:
                    conn = connect(db_path); active = _active_sessions(conn); conn.close()
                    state_bytes, over_hard = gc_sessions(db_path.parent, state_max, active)
                except Exception: pass
                last_gc = time.monotonic()
            for _tid in [t for t, (th, _k) in threads.items() if not th.is_alive()]:
                del threads[_tid]  # prune dead thread entries each poll iteration
            try:
                cfg = load_config(config_path)
                poll = float(cfg["worker"].get("poll_seconds") or 5)
                state_max = _worker_state_max(cfg)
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
            if over_hard:  # re-check size each poll so manual shrink unblocks without restart
                state_bytes = _tree_bytes(db_path.parent); over_hard = state_bytes >= state_max
            active_repos = {key for _tid, (th, key) in threads.items() if th.is_alive()}
            launched = False
            for row in rows:
                if _STOP.is_set():
                    break
                if row["id"] in threads and threads[row["id"]][0].is_alive():
                    continue
                if over_hard:  # hard ceiling: keep queued, journal evidence once, keep polling
                    if row["id"] not in ceiling_seen:
                        ceiling_seen.add(row["id"])
                        msg = f"storage ceiling: .sabo={state_bytes} >= state_max_bytes={state_max}; spawn refused"
                        print(f"sabo worker: {msg} (task {row['id']} stays queued)", file=sys.stderr, flush=True)
                        ev = {"error": msg, "storage_ceiling": True, "state_bytes": state_bytes, "state_max_bytes": state_max}
                        conn = connect(db_path); rid = journal_start(conn, row["id"], "storage", ev); journal_end(conn, rid, 1, ev); conn.close()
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
            if once and not alive and not launched: break
            if _STOP.is_set():
                rc = 130; break
            if once:
                time.sleep(0.05)
                continue
            _STOP.wait(poll)
    finally:
        if _STOP.is_set():
            tags = []
            with _ACTIVE_LOCK:
                procs = list(_ACTIVE_PROCS.values())
            for proc, tag in procs:
                tags.append(tag)
                _killpg(proc.pid, 15)
            deadline = time.time() + 10
            for th, _k in threads.values():
                th.join(timeout=max(0, deadline - time.time()))
            for tag in tags: kill_tagged_leftovers(tag)
            rc = 130
        for sig, handler in old_handlers.items():
            try: signal.signal(sig, handler)
            except (ValueError, OSError): pass
    return rc

USAGE = """sabo - Python runner (v1 steps 9a/9b)
Usage: sabo [--config sabo.toml] <subcommand> [args...]
  init [--dir <ws>] [--force] [--dry-run] | add <repo> [--verify <cmd>] [--name <n>]
  run <repo> "<task>" [--no-review] | status | log <id> | retry <id> [--force] [extra] | worker [--once]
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
    try: cfg = load_config(config_path)
    except Fail as exc: print(f"sabo: {exc}", file=sys.stderr); return 1
    dispatch = {"init": cmd_init, "add": cmd_add, "run": cmd_run, "status": cmd_status,
                "log": cmd_log, "retry": cmd_retry, "worker": cmd_worker}
    if cmd in dispatch:
        try: return dispatch[cmd](cfg, config_path, args)
        except Fail as exc: print(f"sabo: {exc}", file=sys.stderr); return 1
    print(f"sabo: unknown subcommand: {cmd}", file=sys.stderr)
    print(USAGE, file=sys.stderr)
    return 2

if __name__ == "__main__":
    raise SystemExit(main())
