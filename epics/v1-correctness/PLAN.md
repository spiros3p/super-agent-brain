# Epic: v1-correctness — close GLM correctness review C1–C12 + residuals

Baseline: `scripts/sabo.py` at `v1.0.0`. Evidence source:
`IDEAS/raw/2027-1-1-sabo-v1-correctness-review.md` (GLM review,
12 defects: 10 reproduced, C4/C5 by code reading; patch scored
correctness 7.5 → 9.0). One PR per R-step, test-first, black-box
scenario per fix (stubbed `opencode`/`gh`/`gitleaks`, throwaway
repos + local bare remotes). Epic branch → final PR to main, owner
merges. No autonomous merge/deploy.

## Goal

Close every GLM correctness defect C1–C12, every §7 residual
listed below, and the GLM validation revisions D1–D5, with a
regression test per defect. Runner stays fail-closed: scanners
required, known `pr_url` never blanked, no bare `done` without PR
except local-only `done+local_only=1` with `verify=pass` (PF5) —
local-only no-verify exception is D1.

## Step 0 enabler (landed before R1)

Per-repo base override in `scripts/sabo.py` (≤1500 lines, compact):

- `sabo.toml` `[[repos]]` entry may carry `base = '<branch>'`.
  `write_toml` emits it; `cmd_add` preserves existing `base` on
  re-add. Absent key: default behavior unchanged.
- `attach_branch(..., base_override=...)` honors it as
  `base_name`/`base_ref` on both paths: origin →
  `refs/remotes/origin/<base>`; local-only → `refs/heads/<base>`.
  Override prefixes `origin/`, `refs/heads/`,
  `refs/remotes/origin/` normalized off.
- Recorded-base mismatch check compares recorded
  `branch.<t>.opencodeBase` against effective base (both paths).
- Unknown/missing base ref fails closed naming the override
  (`base branch <base> does not exist ...`), before checkout/spawn.
- Plumbing: `execute_task` reads `base` from matching repo entry →
  `task["base_override"]` → `Executor.execute` → `attach_branch`;
  returned `base_name` drives PR `--base` and finalize restore.
- Tests: `test_repo_base_override_cuts_from_override_default_origin_head`
  (fixture repo, second branch `develop`: override leg cuts ticket
  branch from `origin/develop`, recorded base + PR `--base` =
  `develop`; default leg cuts from `origin/HEAD` = `main`; unknown
  base leg fails closed, no spawn, log names it) +
  `test_repo_base_override_local_only_and_unknown`.

## Defect register (C1–C12)

Evidence pointer for every row:
`IDEAS/raw/2027-1-1-sabo-v1-correctness-review.md` §2, line given.

| ID | Defect (one line) | Evidence | Step |
|---|---|---|---|
| C1 | Retry on `done` task erases PR: `pr create` fails (PR exists), state `pushed_no_pr`, `pr_url=""` | §2 C1, line 28 | R1 |
| C2 | Reused pid: recovery trusts `os.kill(pid,0)`, task stuck `running`, retry refused forever | §2 C2, line 29 | R1 |
| C3 | SIGKILLed worker leaves build agent running; recovery does not kill it, orphan dirt blocks retry | §2 C3, line 30 | R1 (+R3 helper) |
| C4 | Same for verify command: run tag only on agent spawn, killed worker leaves verify process running | §2 C4, line 31 | R1 |
| C5 | Nothing stops endless retries: stuck detector deleted, replacement missing | §2 C5, line 32 | R1 |
| C6 | Verify command receives `GH_TOKEN` (repo code runs with full worker env; agent child stripped, verify not) | §2 C6, line 38 | R2 |
| C7 | Network git/`gh` calls (`fetch`, `ls-remote`, `push`, `pr create`) have no timeout, hang forever under repo lock | §2 C7, line 39 | R2 (+R1 list) |
| C8 | One transient `fetch` failure fails task pre-build, zero spawns, manual retry needed | §2 C8, line 40 | R2 |
| C9 | Repo with no verify command delivers nothing: build runs, ends `unverified`, work stashed, no commit/PR | §2 C9, line 46 | R3 |
| C10 | Un-ignored `.env` blocks whole repo: secret-named file leaves checkout dirty on ticket branch, every later task fails pre-build | §2 C10, line 47 | R3 |
| C11 | `.env.template` refused as secret (allowed in v0.9), hits C10 repo block | §2 C11, line 48 | R3 |
| C12 | `sabo add` rewrites `sabo.toml` from parsed config, dropping comments and unknown keys | §2 C12, line 49 | R4 |

Recorded with §2 (line 51): review diff cut at 61,440 bytes sets
`diff_truncated` evidence + PR body; session cleanup daily not
only worker start. Own-fix lessons (§4, lines 65–68): quarantine
`git clean` data loss, verify=none repair-round guard, `[[repos]]`
rewrite order. Behavior changes needing shipped-test updates
(§5, lines 76–81): `test_verify_absent_unverified_not_done`,
`test_scanner_secret_path_quarantine`. Verification baseline
(§6, lines 89–94): 45 shipped + 14 new scenarios, 12/12 suites.

## Owner decisions D1–D5 (as decided) + GLM validation revisions

- **D1 — PR body verify parameterization + local-only unverified
  terminal.** No-verify delivery (C9): work committed, pushed,
  reviewed, PR'd; terminal `unverified` with `verify=none`, never
  bare `done`, never stash-only. PR body parameterizes actual
  verdict: `verify=pass|none|fail`, `review=...`, `pushed=<sha>`
  (replace hard-coded `verify=pass`). Local-only unverified
  terminal: local commit kept, `pushed_sha=<local head>`,
  `pr_url=""`, state `unverified` (not `done`).
- **D2 — quarantine-before-scan + 0700 dirs + same-fs move
  fallback.** Secret-named dirty files moved out of checkout to
  `<state>/runs/<id>/quarantine/` before content scan of rest;
  never `git clean`/`reset --hard` other work (§4 lesson).
  Quarantine dir `0700`, files `0600`. Same-fs move fallback:
  `os.replace` same-fs; cross-fs fallback copy `0600` + verify +
  unlink source. Checkout back to base, clean; other work stashed.
  `.template` allowed with `.example`/`.sample` (C11).
- **D3 — fail_streak in transition helper incl `_fallback_fail`
  raw UPDATE, unverified/pushed_no_pr reset, interrupted bypass
  documented.** `fail_streak` column (migration, default 0);
  single transition helper increments on every path to `failed`,
  including `_fallback_fail` raw UPDATE (routed through helper or
  same increment SQL — no bypass path). Reset on `done`;
  `unverified`/`pushed_no_pr` reset (delivered work, not failure).
  Interrupted bypass documented: `interrupted` neither increments
  nor resets (documented in code + this plan). `sabo retry`
  refuses at streak ≥ 3 without `--force` (C5).
- **D4 — gh pr list timeout day-one, review timeout
  review-lane-only.** `gh pr list --head` lookup (C1 PR reuse)
  gets network timeout day-one (R1, not deferred): all network
  git/`gh` bounded by `[worker] net_timeout_seconds` (default
  120), timeout reported, task fails, lock released. Review
  timeout review-lane-only: `[worker] review_timeout_seconds`
  (default **900**) applied only to review-lane spawns; build
  keeps `run_timeout_seconds` (3600).
- **D5 — XDG session isolation (landed R4 + R5b).** Every opencode
  spawn pins `XDG_STATE_HOME`, `XDG_CACHE_HOME`, `XDG_CONFIG_HOME` to
  per-ticket dirs under `<state>/sessions/<session>/` (0700 incl
  per-session data dir); `OPENCODE_DISABLE_AUTOUPDATE=1` set on every
  spawn. `XDG_DATA_HOME` stays ambient (R5b un-pin; live probe proved
  pinning breaks opencode-go resolution). Wiring: per-session
  `$data/opencode/auth.json` -> real auth file symlink
  (`OPENCODE_AUTH_FILE` or ambient `XDG_DATA_HOME`/home auth).
  `XDG_CONFIG_HOME` pinned to per-session `config` with
  `<XDG_CONFIG_HOME>/opencode` symlink -> real shared config dir;
  child writes under config/opencode reach real shared config
  (accepted surface, see Residuals). Missing-session spawn fallback:
  session-not-found spawn failure retries once without `--session`,
  fallback journaled, ticket not failed for stale session id alone.
  Sweep extension coverage: session sweep/redact covers `.txt`, `.md`,
  `.jsonl`, `.log` plus XDG artifacts (`db`, `-wal`/`-shm`, `json`).
  0700 per-ticket dirs: session + XDG dirs created `0700`. Hourly
  session cleanup (not only worker start). State ceiling:
  `[worker] state_max_bytes` default 15 GiB (`16106127360`), 7-day
  reap + 80% soft cap + hard stop at >= 100%; ceiling scope = `.sabo`
  tree only (see Residuals).
- **D6 — dropped.** Excluded from epic scope. Do not implement.

## Steps R1–R5

### R1 — State machine & recovery (C1–C5, D3, D4 list-timeout)

Scope: `scripts/sabo.py` (tasks/runs schema + transitions +
recovery + `create_pr` + `cmd_retry`), parity tests.
- `fail_streak` migration + transition helper per D3;
  `sabo retry <id> [--force]`, refusal at streak ≥ 3.
- Pid start time: record `/proc/<pid>/stat` field 22 with pid at
  claim; recovery alive only on pid+starttime match; legacy
  pid-only rows keep old behavior (C2).
- Run tag journaled before spawn for build and verify (C3/C4);
  recovery kills tagged leftovers, then preserves orphan edits
  via existing preserve path (shared helper lands R3).
- PR reuse (C1): `pr create` failure → `gh pr list --head <branch>`
  lookup, network timeout day-one (D4); known URL reused, never
  blanked; outage → `pushed_no_pr` with URL kept.
Tests: reused-pid live process not/stale recovered correctly;
live worker task not recovered by second worker; SIGKILL
mid-build and mid-verify → orphan dead, task `interrupted`;
retry `done` with create-fails/list-returns-URL keeps `pr_url`;
streak increments via `Executor.fail` and `_fallback_fail`,
resets on done/unverified/pushed_no_pr, interrupted bypass,
retry refusal + `--force` succeeds.

### R2 — Secret boundary & network (C6–C8, D4)

Scope: `scripts/sabo.py` (`run_verify` env, `git`/`gh` call sites,
fetch path, spawn timeouts, `[worker]` config), parity tests.
- Verify runs token-free (same `GH_TOKEN` strip as agent spawn);
  `gh` paths keep token (C6).
- `[worker] net_timeout_seconds` default 120 on `fetch`,
  `ls-remote`, `push`, `pr create` (+ `pr list` from R1);
  timeout → `timed out` failure, no hang under lock (C7).
- Fetch retry: up to 3 attempts, 2s/4s backoff, then fail with
  reason (C8).
- Review timeout review-lane-only (D4): review spawns bounded by
  review timeout only; build timeout unchanged (§7 residual).
Tests: verify child sees no `GH_TOKEN`, `gh` child does; stubbed
hanging fetch/ls-remote/push/pr-create fail bounded wall-time;
fetch fails twice then succeeds → build spawns; sleeping reviewer
killed at review timeout, sleeping build unaffected.

### R3 — Work preservation & no-verify delivery (C9–C11, D1, D2)

Scope: `scripts/sabo.py` (`_preserve_dirty`, finalize, recovery,
verify-none path, `create_pr` body, quarantine paths), parity
tests (2 shipped tests updated per §5).
- Shared preserve/quarantine helper for recovery path: extract
  one helper (scan → quarantine/stash/patch decision) used by
  finalize cleanup, recovery orphan-stash (R1), and dirty-finish
  paths. No duplicate scan/move logic on two paths.
- Quarantine-before-scan per D2 (0700 dir, 0600 files, same-fs
  move fallback, no `git clean`/`reset --hard` of other work).
- `.template` allowed (C11); other work stashed normal dirty finish.
- No-verify delivery per D1 (C9): commit → push → review → PR,
  terminal `unverified`; local-only unverified terminal; PR body
  verify parameterization; review-repair round treats
  `verify=none` as pass-through, not failure (§4 guard fix).
Tests: updated `test_verify_absent_unverified_not_done`
(committed/pushed/PR'd, `unverified`, no stash) and
`test_scanner_secret_path_quarantine` (`.env` in quarantine,
base clean, other-work stash, next task runs); `.env.template`
allowed end-to-end; cross-fs (EXDEV) move fallback keeps content
+ mode, removes source; recovery leg: SIGKILL orphan dirty edits
preserved/quarantined via same helper; local-only no-verify ends
`unverified`, not `done`.

### R4 — Config fidelity & session state (C12, D5, §2 recorded)

Scope: `scripts/sabo.py` (`cmd_add`, `write_toml`, `spawn_opencode`
env, `Executor.spawn`, `_sweep_session_logs`, `gc_sessions`,
review evidence/PR body), parity tests.
- `sabo add` rewrites only `[[repos]]` blocks (C12): all other
  text byte-identical, blocks keep place before tables (§4 order
  lesson); Step 0 `base=` key survives rewrite.
- Session isolation per D5 as amended by R5b (DATA stays ambient):
  XDG pin set on every spawn (build/review/repair/fallback),
  per-ticket 0700 dirs; missing-session spawn fallback once
  without `--session` + evidence; sweep extension coverage
  incl XDG artifacts; hourly session cleanup (not only start).
- `diff_truncated` set in review evidence + PR body when diff
  cut at 61,440 bytes (§2 recorded).
Tests: add preserves comment + unknown `[owner]` table
byte-identical, keys appended at file end land in right table;
spawn env `XDG_*` distinct per ticket, dirs mode `0700`;
missing-session stub → fallback spawn succeeds w/ evidence;
sweep redacts/removes `.jsonl`/db-wal artifacts; truncated
review sets `diff_truncated` in evidence + PR body.

### R5 — Residuals & release (§7)

Scope: docs/evidence on epic branch, final PR. No new features.
- Live harness smoke: DROPPED by owner (D6) — stub-proven only;
  see Residuals accepted below. (Original R5 scope line kept
  here only as history of the drop.)
- Interrupted rebuild-from-scratch: accepted/documented —
  partial work kept in stash, retry rebuilds; efficiency
  deferred, not a correctness defect (§7).
- Name-based refusal narrower than v0.9 (`.envrc`, `*.p12`,
  `*.pfx`, `.netrc` not name-refused): record decision in R5 —
  add names or document both content scanners cover; no silent gap.
- Full verification: parity suite + `scripts/run-tests.sh`;
  GLM whole-epic review of final diff vs `v1.0.0` baseline.
Tests: suite green at current count (14 shell suites + pytest
incl. parity; GLM §6 12/12 was the v1.0.0 baseline);
GLM review findings fixed or residuals explicitly accepted.

## Exit criteria

- Step 0: base-override parity tests green; default still
  `origin/HEAD`; `scripts/sabo.py` ≤ 1500 lines.
- Parity green: full `tests/blackbox/test_runner_parity.py` green.
- Suite green: `scripts/run-tests.sh` green (14 shell suites +
  pytest incl. parity at PLAN writing).
- Every C1–C12 row: regression test present, fails pre-fix /
  passes post-fix (2 shipped tests updated per §5 where intended).
- GLM whole-epic review on final epic diff: findings closed or
  residuals accepted in writing.
- Final PR to main for owner merge (owner merges; no autonomous
  merge/deploy). Version call at end: **v1.0.2 vs v1.1.0** —
  owner picks on final PR (patch-level correctness vs base
  override + session isolation as features); nothing pre-tagged.

## Residuals accepted

- **Interrupted tasks rebuild from scratch.** Partial work is
  preserved in the stash; retry re-runs the build from base.
  Correct (work not lost, checkout clean), not efficient;
  efficiency deferred, not a correctness defect.
- **No live-harness gate.** D6 live-smoke dropped by owner. The
  runner is stub-proven only (stubbed `opencode`/`gh`/`gitleaks`,
  throwaway repos + local bare remotes); absence of live-host
  validation is accepted.
- **Name-refusal set.** `secret_name_match` refuses `.env*`
  (except `.env.template`/`.example`/`.sample`), `.envrc`,
  `.netrc`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `id_rsa*`
  (except `id_rsa.pub`), and `id_ed25519*`. Rationale:
  scaffold-safe refusal covers real credential filenames without
  re-adding `secrets*`/`credential*` prefixes (v1 C3 regression);
  content scanners stay the backstop for other secret-shaped files.
- **Ambient shared session DB growth.** `XDG_DATA_HOME` stays
  ambient (R5b live-probe: pinning breaks opencode-go resolution);
  real opencode's shared session DB under ambient data dir grows
  outside `.sabo` session sweep/redaction and outside 15 GiB ceiling
  scope. Accepted; binding it breaks provider resolution.
- **State ceiling scope limit.** 15 GiB `state_max_bytes` measures
  and governs only the `.sabo` tree (7-day reap, 80% soft cap reaps
  oldest non-active sessions, >= 100% hard stop keeps tasks queued
  with evidence; active/quarantine dirs never reaped). Repo checkouts
  and ambient XDG data are outside scope. Accepted.
- **CONFIG symlink surface.** Per-session `XDG_CONFIG_HOME/opencode`
  is a symlink to the real shared config dir, so child writes under
  that path reach real shared config despite 0700 session dir.
  Accepted (required for real config).
