# Epic: local-only-sessions — delete remote executors, drop caps, persistent role sessions

Source: owner directive 2026-12-29, refined by grilling (Q1–Q17 settled) + roundtable
(DeepSeek standing session + Qwen `nvidia/qwen/qwen4-35b-a3b#thinking`, adjudicated below).
Threat/perf model: single-operator self-hosted container/host; no resource manager.

## Decisions (grilled)

- Everything remote deleted (code, docs, guard paths, tests). History stays.
- No parallel-executor cap: slot locks, `LOCAL_MAX_EXECUTORS`, RAM admission and the
  500MB floor all removed. 1 active task per repo stays (queue running row + repo flock).
- Persistent opencode sessions per (repo × role): role = base lane minus `-fallback`;
  deterministic IDs `ses_<queue_slug(repo)>_<role>`; per-role XDG dirs
  `.opencode-exec/sessions/<queue_slug(repo)>__<role>/`; smoke ephemeral; `--standalone`
  kept; no auto-reset (manual delete = reset); silent recreate on missing session
  (with a creation NOTE in last-run, see R3 contract).
- Version: minor bump 0.6.0 at promotion. Final epic→main PR left unmerged for owner.

## Roundtable adjudication (accepted adjustments folded into steps)

- ADR first (Qwen #9, DeepSeek #6): new ADR supersedes ADR-009's B3 amendment text
  (locked ADRs are never rewritten) + RISK-LOG entry before deletions.
- Review-session continuity is owner-intended (same review session across rounds of a
  ticket, per grilling example). Qwen #1 cross-ticket contamination is an accepted
  tradeoff, mitigated by: head-bound verdict marker (stale head fails closed), S1
  integrity digest per run, brief-mandated diff/Scope context. Revisit if critic/
  verdict anomalies appear. NOT excluded from persistence.
- Session DB lifecycle (DeepSeek #1, Qwen #2): per-role dirs 0700 + auth symlink refresh
  per dispatch (existing pattern); sqlite excluded from transcript sweep = documented
  residual risk in RISK-LOG; no auto-purge (compaction agent exists, fidelity unverified);
  operator reset = delete role dir. Old per-ticket `data/` dirs untouched (evidence).
- Pump without caps (DeepSeek #2, Qwen #5/#6/#7): batch-barrier drain retained (spawn
  all queued repos in parallel, wait all, finalize all); `--max` still bounds tickets
  per drain; `ensure-local` hoisted to once per drain, `stop-local` once at drain end
  (not per-ticket finalize); jobs-record refusal kill-path deleted (record-only ledger,
  I/O failure warns); JOB_ID made unique per spawn (pid+epoch+counter+repo).
- Ledger appends under parallelism (DeepSeek #5): one locked append helper
  (`ledger_append_locked` in ledger-lib.sh, per-file flock + header init under lock)
  for dispatch-outcomes/review-outcomes/dirty-finishes writers.
- Deletion inventory grep-complete (DeepSeek #3, Qwen #4): doctor runner-scheme check,
  runtime-facts runner endpoint, ledger-lib remote source/FD refs, dispatch-rules remote
  modes, tests/remote-harness.sh + fixtures dir, guard remote test surgery, IDEAS rows
  IDEA-006/009 closure, generated suite-list regen. Correction: workspace.conf has no
  runner keys (remote password lives in OPERATIONS custody text + env file convention).

## Steps (step branch + PR into epic each; standing DeepSeek reviewer PASS before merge)

- R0 ADR + risk: `DECISIONS/ADR-015-local-only-execution.md` (supersedes ADR-009 B3
  amendment: remote deleted, caps removed, persistent role sessions + accepted risks)
  + `RISK-LOG.md` line + DECISIONS/README index row.
- R1 Remote deletion: delete remote entry/libs/fixtures/harness/REMOTE_RUNNER.md;
  dispatch-guard `--remote`/`--repo` paths; dispatch-rules remote modes; doctor runner
  check; runtime-facts runner endpoint; ledger-lib remote refs (keep 11-col row
  tolerance? decide in-step: prune remote source writing, keep reader tolerance);
  remote outcome rows; guard/remote test surgery; IDEAS-006/009 rows closed;
  `generate-suite-list.sh --write`. Acceptance: grep proof zero live remote refs
  (history allowlist), suites green (41 expected), shellcheck clean.
- R2 Caps/RAM/pump: delete slot machinery + `LOCAL_MAX_EXECUTORS`/`SABO_LOCAL_WORKERS`
  readers, mem admission/floor, jobs cap refusal; pump drain rework (unique JOB_ID,
  ensure-local once, stop-local at drain end, barrier retained, `--max` kept);
  locked ledger appends; doctor `free` FAIL→remove (keep flock/pgrep FAIL,
  supervisorctl WARN); state-audit/CHECKS U13 wording; lock-suite rewritten.
  Acceptance: pump tests (3+ repos parallel, same-repo serial, --max, sibling failure),
  concurrent-append test, suites green.
- R3 Persistent sessions: MODEL_STATE split from per-ticket STATE (logs/transcripts/
  capture stay per-ticket); role key + deterministic IDs via queue_slug; smoke ephemeral;
  `--session-id` flag precedence over generated ID; auth resolution order preserved;
  session-creation NOTE marker in role dir; S1 integrity/permission/capture unchanged.
  Tests: same repo+role reuse (ID+dir), fallback rung reuse, different role/repo differ,
  smoke ephemeral, delete-dir recreate, exec suite s1/s2 sections green.
  Acceptance: suites green; live continuity evidence on epic tip: cont-1 (created) →
  cont-2 (continued, BANANA42 recall), per last-run session notes.
- R4 Docs sweep: ROUTING (remote/caps/session paragraphs), executor-dispatch skill
  (remote-first step deleted, session reuse documented), OPERATIONS (runner password
  bullet removed), INIT (no remote runtime text to remove — verify), README claims,
  scripts/README rows, `.agents/tools/` index if referenced.
- F1 Promotion: VERSION 0.6.0 + CHANGELOG [0.6.0] (breaking notes: remote gone, caps
  gone, session semantics) + PRODUCT status; whole-epic final review; epic→main PR
  left unmerged for owner; tag/release by owner.

Status: R0–R4 landed (PRs #93–#97); F1 promoted 0.6.0; final whole-epic review fixes applied (per-(repo,ticket) run state, doctor `free` removal, release-docs accuracy) on `opencode/local-finalfix`.
