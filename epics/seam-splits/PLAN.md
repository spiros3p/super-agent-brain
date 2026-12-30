# Epic: seam-splits — split opencode-exec.sh and queue-pump.sh at seams (IDEA-092/093)

Source: `IDEAS/INDEX.md` IDEA-092 (exec, L/M) + IDEA-093 (pump, M/M), from
glm5.4 audit P1-6; carried as Should-fix #5 of the 2026-12-29 post-v0.7.0
whole-repo audit. Behavior-identical refactor: no logic, message, or
ledger-format changes. Roundtable 2026-12-30: builder + DeepSeek (standing
session) + Qwen (`nvidia/qwen/qwen4-35b-a3b#thinking`, ses_d38e5202);
adjudicated below. Final whole-epic review by GLM
(`nvidia/z-ai/glm-5.3-flash`, nvidia) per owner. Work-review during steps:
standing DeepSeek reviewer (ponytail-review §4), Ship-gated per step.

## Adjudicated decisions

- **Libs are function-only, side-effect-free at source time** (repo
  convention: conf-lib/queue-lib/ledger-lib headers). Each new lib header
  carries a globals contract: read / written / FDs touched / commands
  called. Entry's declaration block is the single globals map; extend it
  for every global libs touch. No exports, NO variable renames, preserve
  every `${VAR:-}` guard (`set -u` live).
- **Never** upgrade `set -euo pipefail` (no `-E`, no ERR trap): the
  `|| rc=$?` capture idiom depends on plain `set -e` (Qwen Q3).
- Trap arms/clears, FD opens, `cd`, capture pipelines keep exact relative
  positions (they may move verbatim inside wrapped functions; traps are
  global). Source all libs at entry top before arg parse.
- **≤600 lines applies to entry AND every lib** (DeepSeek+Qwen Q4). Entry
  cannot reach 600 by extraction alone (~1000 after function moves), so
  main-flow blocks are first wrapped into phase functions IN PLACE
  (Qwen W-step; DeepSeek phase functions concur). Size guard asserts land
  with the step that first satisfies them.
- Self-edit crash: libs sourced at entry top are parsed before spawn, so
  lib edits mid-run no longer corrupt the wrapper; entry edits still can
  (shrinks to entry-only). Self-snapshot re-exec deferred — measure first.
- Pump: dead `fin_rc==1` branch left dead (pre-existing; note in PR body,
  do not "fix" in a behavior-identical split).

## Steps

- **S1 Wrap (exec, in place):** wrap contiguous main-flow blocks into
  phase functions in `opencode-exec.sh` itself — brief gates, sync/attach
  (trap arms verbatim), run-state setup, spawn args + spawn, post-run
  evidence (marker/as-run/receipt), finish (scripted-commit call,
  restore, dirty-finish orchestration). Zero moves between files, zero
  logic change; wrapped functions return 0 on normal fallthrough so
  `set -e` call sites behave identically (die paths unchanged). Proof:
  exec suite + full suite green unchanged; `git diff -w` shows only
  function headers/calls.
- **S2 Extract exec-facts + exec-sync:** `scripts/exec-facts.sh`
  (endpoint_origin_host, yaml_value_clean, build_runtime_facts,
  sweep_session_transcripts ≈290 lines) and `scripts/exec-sync.sh`
  (repo_slug, dirty_lines, dispatch_repo_of, check_branch_base,
  restore_on_preexec_fail, plan_snapshot_digest ≈180). Pure cut-paste of
  function bodies + attached comments; entry sources both at top.
  Fixture cp lists gain the libs (`opencode-exec.test.sh`,
  `ledger-lib.test.sh`, `tests/test-opencode-exec-lock.sh`); exec.test
  merge-base grep seam (410-412) repoints to exec-sync.sh.
- **S3 Extract exec-outcome:** `scripts/exec-outcome.sh`
  (record_review_verdict, record_as_run_review, run_scripted_commit,
  restore_and_finish, finalize_run + write_dispatch_outcome,
  dirty_finish_ticket_file, dirty_finish_ticket — S1 phase functions
  move whole). Entry keeps usage/die/secret_redact_all, arg parse,
  gate calls, spawn call, orchestration; entry ≤600 lands in S4.
- **S4 Gates/spawn extraction, entry ≤600:** `run_brief_gates` +
  `run_approval_gates` stay entry-side calls; `sync_and_attach` +
  `attach_branch` move into `scripts/exec-sync.sh`;
  `setup_run_state` + `build_spawn_args` + `spawn_executor` move into
  new `scripts/exec-spawn.sh`. Lands entry ≤600; add ≤600 asserts
  (entry + all exec libs) to exec suite; `test-executor-mode.sh`
  absence grep extends to `exec-*.sh`.
- **S5 Pump split:** `scripts/pump-queue.sh` (next_queued, brief_of,
  read_args, arg_value, exec_pidfile, parked_file, write_sidecar_marker;
  header notes ARGS write), `scripts/pump-prepare.sh`
  (run_one_prepare), `scripts/pump-finalize.sh` (run_one_finalize with
  critic block extracted as `critic_verdict` function inside the lib —
  named for the guide’s future shared-critic consumer, not built here).
  Entry keeps fail/arg parse/singleton lock/B_* arrays/main loop/
  refresh_quota_snapshot. PREP_* contract (pump comment ~86-91) promoted
  verbatim into lib headers; prepare/finalize never called in subshells.
  queue-pump.test cp list gains libs; ≤600 asserts in pump suite.
- **F1 Promotion:** VERSION 0.7.2 + CHANGELOG [0.7.2] (refactor,
  behavior-identical; dead-branch note) + PRODUCT status; IDEA-092/093
  rows deleted from INDEX with closure clauses; PLAN status. Whole-epic
  final review by GLM; epic→main PR left unmerged for owner merge/tag.

## Deferred / rejected

- Self-snapshot re-exec of entry (crash-class full fix) — measure post-split.
- `set -E`/ERR-trap upgrade — rejected (behavior change).
- Variable renames/exports, shared pump-critic lib — rejected/deferred
  (guide Epic C territory).

Status: S1-S5 landed (PRs #118 wrap, #119 facts/sync, #120 outcome, #121 spawn, #122 pump), F1 promoted 0.7.2; GLM whole-epic final review pending at promotion time; epic-to-main PR pending owner merge/tag. IDEA-092/093 closed by this epic.
