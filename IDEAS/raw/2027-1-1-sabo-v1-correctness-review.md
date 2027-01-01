# SABO v1.0.0 — Correctness & logic: defects, fixes, patch

**Scope:** `scripts/sabo.py` at tag `v1.0.0` (`2f2fb3f`). Container packaging and the parallel-work cap are settled and out of scope, as agreed.
**Deliverable:** `sabo-v1.0.1-correctness.patch` — a git diff against `v1.0.0` (3 files, +548/−71). It applies with `git apply` to an untouched clone.

---

## 1. Result

| | Before (v1.0.0) | After patch |
|---|---|---|
| Reproduced correctness defects open | 12 (10 reproduced, 2 confirmed by code reading) | 0 |
| Black-box scenarios passing | 45 | 59 (45 shipped, 2 updated on purpose; 14 new) |
| Complete shipped runner on a clean host | 12/12 | 12/12 (verified on a clean `v1.0.0` clone with only the patch applied) |
| Runner size | 1,445 lines | 1,599 lines |
| **Correctness & logic** | **7.5 / 10** | **9.0 / 10** (see §7 for why not 10) |

Ten of the twelve defects below were reproduced against the real CLI (stubbed `opencode`/`gh`/`gitleaks`, local bare remotes) before the fix; C4 and C5 were confirmed by reading the code. Every fix has a regression test. I ran one of the new tests against the unfixed code to confirm it fails there.

---

## 2. Defects found and fixed

### State machine and recovery

| # | Defect (reproduced) | Scenario | Fix |
|---|---|---|---|
| C1 | **Retrying a finished task erased its PR.** A follow-up on a `done` task re-ran the pipeline; `gh pr create` failed because the PR already exists; the task became `pushed_no_pr` with `pr_url` set to `""`. | `sabo retry <done-id> "add a second file"` → state `pushed_no_pr`, PR URL gone. | On `pr create` failure, look up the open PR for the branch (`gh pr list --head`) and reuse its URL. A known URL is never blanked; during a GitHub outage the task is `pushed_no_pr` but keeps its URL. |
| C2 | **A reused pid left a task stuck forever.** Recovery trusted `os.kill(pid, 0)`; after a crash or reboot another process can hold the old pid, so the task stayed `running` and `sabo retry` refused it. | Insert a `running` task whose pid is a live unrelated process; run the worker → still `running`; `sabo retry` → "not retryable". | Record the worker's process start time (`/proc/<pid>/stat` field 22) with the pid. Recovery treats a pid as alive only when the start time matches. Rows from before the patch keep the old behaviour. |
| C3 | **A killed worker left its build running.** After `SIGKILL` (for example the OOM killer) the agent process kept running; the next worker's recovery pass did not kill it, and the retry failed on the dirty tree the orphan had left. | Kill the worker mid-build; run the worker again → orphan alive, task `interrupted`; `sabo retry` → `failed`. | Journal the run tag before the process starts; recovery kills every process carrying that tag, then stashes the orphan's half-finished edits so the retry can start. |
| C4 | **The same for the verify command.** The run tag was set only on the agent spawn, so a worker killed during verify left the test process running. | Kill the worker during a 60-second verify; run recovery → process still alive. | Verify runs are tagged and killed the same way. |
| C5 | **Nothing stopped endless retries.** The stuck detector was deleted, but its planned replacement was missing. | Three identical failures, then `sabo retry` accepted a fourth. | `fail_streak` on the task, incremented by the state transition itself (so every path to `failed` counts), reset on success. After 3, `sabo retry` refuses without `--force`. |

### Secret boundary and network

| # | Defect (reproduced) | Scenario | Fix |
|---|---|---|---|
| C6 | **The verify command received `GH_TOKEN`.** The runner strips the token from the agent's environment but ran the repo's verify command (which executes repo code) with the full worker environment. | Verify command writes `$GH_TOKEN` to a file → the token; the agent child saw `None`. | Verify runs with the same token-free environment as the agent. |
| C7 | **Network git and `gh` calls had no timeout.** `fetch`, `ls-remote`, `push` and `pr create` could hang forever while the per-repo lock was held. Only the verify command had a timeout. | A `git fetch` that never returns: the worker did not finish within 20 s and never would. | `net_timeout_seconds` (default 120) on all four; a timeout is reported as `timed out` and fails the task. |
| C8 | **One transient fetch failure failed the task before any build.** | First `fetch` fails with a resolve error → `failed`, zero model spawns, manual retry needed. | Up to 3 fetch attempts (2 s, 4 s backoff), then fail with the reason. |

### Work preservation

| # | Defect (reproduced) | Scenario | Fix |
|---|---|---|---|
| C9 | **A repo with no verify command delivered nothing.** The build ran, the task ended `unverified`, the work was stashed, no commit or PR. | `sabo add` a repo without npm scripts, Makefile or pytest → first run is a paid build that ends in a stash. | The work is committed, reviewed, pushed and PR'd; the terminal state is `unverified` with `verify=none`, never a bare `done`. |
| C10 | **An un-ignored `.env` blocked the whole repo.** A secret-named file left the checkout dirty on the ticket branch; every later task in that repo failed without a build. | Agent writes `.env` → task `failed`; next task → `failed` with only a `finalize` run. | The named files are moved to `<state>/runs/<id>/quarantine/` with mode `0600`; the agent's other work is stashed as a normal dirty finish; the checkout returns to base, clean. |
| C11 | **`.env.template` was refused as a secret** (allowed in v0.9) and hit C10. | Agent writes `.env.template` → `failed`, repo blocked. | `.template` joins `.example` and `.sample` as allowed template names. |
| C12 | **`sabo add` rewrote `sabo.toml` from the parsed config,** dropping comments and unknown keys. | Add a comment and an `[owner]` table, run `sabo add` → both gone. | Only the `[[repos]]` blocks are rewritten; all other text stays byte-identical, and the blocks keep their place before the tables. |

Also recorded now: a review whose diff was cut at 61,440 bytes sets `diff_truncated` in the evidence and in the PR body, and session cleanup runs daily instead of once at worker start.

---

## 3. The four issues you kept

All four are fixed by this patch: C9 (no-verify delivery), C10 (repo blocked by a secret-named file), C5 (consecutive-failure stop), and the diff-truncation record.

---

## 4. Two defects in my own fixes, found while reviewing them

A strict review of the patch found two bugs I had introduced. Both are fixed and tested.

- **Data loss in the quarantine.** My first version ran `git clean -fd` after moving the secret file; that also deleted the agent's other work before it could be stashed. The fix now unstages and stashes the rest; it never resets hard or cleans.
- **A repair round on a repo without a verify command failed.** Enabling the no-verify path exposed that the review-repair step treated `verify=none` as a failure. I confirmed the test fails without the one-line guard (`state=failed verify=fail`).

A third finding came out of a failing test of mine: the rewriter placed `[[repos]]` at the end of `sabo.toml`, so a key appended at the bottom landed in a repo entry instead of `[worker]`. The rewriter now keeps the original order.

---

## 5. Behaviour changes you should know about

Two shipped tests pinned the old behaviour and are updated in the patch:

| Test | Old assertion | New assertion |
|---|---|---|
| `test_verify_absent_unverified_not_done` | nothing committed, work stashed, no PR | committed, pushed, PR opened, state `unverified`, no stash |
| `test_scanner_secret_path_quarantine` | checkout stays on the ticket branch, `.env` left in the tree | checkout back on base and clean, `.env` in the `0600` quarantine dir, other work in a stash, next task runs |

New config key: `[worker] net_timeout_seconds` (default 120). New task column: `fail_streak`, added by migration on first start. New retry flag: `sabo retry <id> --force`.

---

## 6. Verification

| Check | Result |
|---|---|
| Each defect established before the fix | 10 reproduced (two needed a second run to fix my own test harness); C4 and C5 by code reading |
| Shipped black-box suite on the patched runner | 45 of 45 (2 updated as above) |
| New regression tests | 14 of 14, including: a live worker's task is **not** recovered by a second worker; pid start-time field matches `/proc` field 22 |
| Complete shipped runner (`scripts/run-tests.sh`) on a clean `v1.0.0` clone with only the patch | 12 of 12 suites, 59 black-box scenarios, 114 s |
| `git apply --check` on an untouched `v1.0.0` clone | clean |

---

## 7. What is not closed, and why 9 rather than 10

- **No live harness.** `opencode`, `dsh`, real `gh` and real network failures are stubbed. The timeout and PR-reuse logic depend on `gh pr list --head` and on killing a hung process group, which a live run should confirm once.
- **Session cleanup has nothing real to clean.** The runner no longer isolates opencode's on-disk state per task (v0.9 set `XDG_*` directories), so opencode's global session database grows regardless of the 7-day cleanup. This is a design gap against the changelog's claim, not a logic error; it needs a decision on where session state should live.
- **An interrupted task rebuilds from scratch.** The partial work is kept in a stash, but a retry re-runs the build. Correct, not efficient.
- **Review uses the full run timeout** (default 1 hour) for a hung reviewer.
- **Name-based refusal is narrower than v0.9:** `.envrc`, `*.p12`, `*.pfx`, `.netrc` are no longer refused by name. Both content scanners still cover them.

Given the evidence available, 9 is the honest number: every reproduced logic defect is closed and pinned by a test, state transitions are total and guarded, and recovery is correct for a crash, a reboot with pid reuse, and a kill during both build and verify. The last point needs a live run.
