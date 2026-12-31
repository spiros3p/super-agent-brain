# Epic: sonnet-audit — phase 1 fixes from Sonnet 5.6 audit of v0.7.0 (v0.8.0)

Source: `IDEAS/raw/2026-12-30-sonnet5.6-sabo-audit-v0.7.0.md` (baseline
v0.7.0 `27ced02`; verified against v0.7.2 tree at roundtable). Roundtable
2026-12-30: builder + DeepSeek (standing session) + Qwen thinking
(ses_d38e5202...); owner decisions interleaved. Work-review per step:
standing DeepSeek reviewer (ponytail-review §4), Ship-gated. Final
whole-epic review: GLM (`nvidia/z-ai/glm-5.3-flash`, nvidia) per owner.
Epic→main PR left unmerged for owner merge/tag.

## Owner decisions (2026-12-30)

- **S2 ruleset:** init prompts to apply the GitHub ruleset with brief
  instructions; doctor **WARNs** (not FAIL) when the default branch lacks
  one. Merge-time refusal on unverified default branch stays.
- **E1 pump:** minimal finish-as-each-ends (`wait -n`) **included**;
  refill/global cap (P2/P1) deferred.
- **U1:** approver value lives in init-written local config; doctor
  **FAILs** when no approver resolves anywhere.
- **Timeout default:** `EXEC_TIMEOUT_SEC=3600` (0 = explicit off).
- Phase 2 (S4, C2, C3, C4, S1 implementation) is a later epic → 0.9.0.

## Adjudicated decisions

- **Verification corrections folded in:** E3 extends the existing 0.7.1
  scanner-0 path refusal (secret names) with a junk category — no new
  machinery. S3 splits: review-lane web-tool deny is phase 1; egress
  sandbox rides the S1 spike. S4 (phase 2) gates the FULL env-hook family
  (`OWNER_CONFIRM_GH_BIN`, `GH_AGENT_BIN`, `GH_BIN`, `GH_AGENT`,
  `TOKEN_SCOPE_GH_BIN`), not only owner-confirm.
- **C1:** staged scan feeds added lines only (hunk-aware `-U0` extraction
  in scripted-commit, not naive `grep '^+'`); brief patterns tightened to
  literal-secret shapes (quoted ≥10 / mixed-class ≥8, excluding dotted
  identifiers, `$`-refs, `${{ }}`); token-prefix patterns stay
  context-free. A1 fixture (6 pass / 9 refuse) becomes the test spec.
- **S6:** gitleaks **required fail-closed** (scripted-commit rc24 when
  absent, unstage; doctor FAIL tier; pinned checksum-verified install in
  init + CI step) **plus** deterministic patterns for the 9 A1 formats.
  No entropy heuristics.
- **Exceptions:** tracked `scripts/secret-exceptions.tsv`
  (pattern_name, path/ticket scope, reason, epoch); token-prefix patterns
  never exceptable; every excepted hit WARN-logged; staged scan reads the
  base-ref copy (no same-commit self-exemption), brief scan reads worktree
  copy; malformed file fails closed; NO env override.
- **U1:** tracked `workspace.conf` ships `# OWNER_CONFIRM_USER=` empty;
  gitignored `scripts/workspace.local.conf` (0600) read via new
  `conf_value_local` (local first, same commented-form parser/last-wins),
  scoped to OWNER_CONFIRM_USER in phase 1. init prompts and writes local
  file; init migrates an existing tracked non-empty value into local file
  and clears tracked line. Release-scan test (exec or doctor suite):
  tracked conf carries no non-empty approver. Doctor FAILs when unresolved;
  doctor names the resolving file. This repo: owner line moves to local
  file during S2 (never committed).
- **E2:** recovery after `sync_and_attach` fetch/base, before dirty die:
  dirty + current branch == `opencode/<ticket>` → named stash
  (`sabo crash-recovery ticket=<t> ts=<epoch>`, include-untracked, exempt
  pathspec), restore base, dirty-finish ledger/ticket, WARN with stash
  ref + unpushed-commit count, proceed. Else refuse as today; stash
  failure refuses.
- **E3:** scanner-0 junk category (`coverage/`, `dist/`, `build/`,
  `node_modules/`, `__pycache__/`, `*.tsbuildinfo`, `*.pyc`, `.DS_Store`,
  `*.log` scoped, `local-config*`) for newly added paths only + guards
  `COMMIT_MAX_NEW_FILES` (default 50) / `COMMIT_MAX_DIFF_LINES` (default
  5000) from workspace.conf; rc21 channel with distinct
  `BLOCKED-JUNK-PATH` ledger reason; manual owner commit is the override.
  Per-repo allowlist config deferred.
- **E1:** `EXEC_TIMEOUT_SEC` (workspace.conf commented-form, default
  3600, 0=off; no env override, no lane-json field). GNU
  `timeout --signal=TERM --kill-after=30s` wraps only the model spawn in
  both arms (capture + direct), `{REPO_LOCK_FD}>&-` preserved; wrapper
  survives, rc124 flows normal failure paths (no commit of partials).
  Pump minimal `wait -n`: finalize each job as it ends (pid→slot map),
  batch collect unchanged, no refill; `--max`/stop-local semantics kept.
- **S2:** `production` always refused. Base == detected default branch
  (origin/HEAD / gh) merges only with a verified active ruleset covering
  it (gh api at merge time, fail closed on unparseable); non-default
  bases keep `PR_MERGE_ALLOWED_BASES` (default `dev`).
  `PR_MERGE_ALLOWED_BASES` can never open a default branch. init prompts
  to apply ruleset via gh api as owner with brief instructions; doctor
  WARNs when missing (names GitHub-Free-private limitation). **Pre-merge
  owner step:** ruleset must exist on this repo's `main` before S6 merges
  (else this repo's own merges refuse by design).
- **S3-deny:** review/review-fallback injected config denies webfetch +
  websearch (exec-spawn); other lanes unchanged.
- **S1 spike (ADR-019, doc-only):** isolation options table (separate
  user / container / GitHub-posted required check + model proxy), egress,
  honest non-goals; no code slice claiming S1 closure.

## Steps

- **S0 Intake:** index the raw audit in `IDEAS/INDEX.md` (all 26 items:
  phase-1 open, phase-2 parked w/ trigger, unscheduled parked w/ trigger;
  owner-decision flags on M1/M2/U4/U6/S2-per-decision-recorded).
- **S1 Scanner (C1+S6):** added-lines staged scan, tightened brief
  patterns, 9-format deterministic patterns, exceptions TSV, gitleaks
  required (rc24 + doctor FAIL + init/CI pin). Acceptance: A1 6-pass/9-refuse
  + A2 exit 0 + real token on added line still refused.
- **S2 U1 approver:** local-conf mechanism + init prompt/migration +
  tracked-value scan test + doctor FAIL/name-source.
- **S3 E2 recovery:** dirty-gate crash recovery per above.
- **S4 E3 junk+guards:** scanner-0 junk category + count/size guards.
- **S5 E1 timeout + wait-n:** EXEC_TIMEOUT_SEC spawn wrap + pump
  finish-as-each-ends (no refill).
- **S6 S2 ruleset:** default-branch ruleset verification in pr-merge +
  doctor WARN + init prompt-apply. Blocked on owner ruleset pre-step.
- **S7 S3-deny:** review-lane web-tool deny.
- **Spike S1:** ADR-019 doc-only.
- **F1 Promotion:** VERSION 0.8.0 + CHANGELOG [0.8.0] (breaking,
  pre-1.0) + PRODUCT; phase-1 IDEA rows deleted w/ closures (phase-2 rows
  stay parked); GLM whole-epic final review; epic→main PR owner-merged.

## Deferred (recorded)

Phase 2 (0.9.0): S4 full hook-family gating + bot-identity check;
C2 review-session independence (per prompt: ephemeral per DeepSeek vs
per-(repo,ticket) persistent per Qwen — adjudicate then, ADR-015
addendum either way); C3 structured verdict (SABO_FILES block, exact
diff-set equality, old marker → malformed; skills co-ship);
C4 builder model from dispatch-log (interim trust until S1).
S1 implementation after spike. S5, P1–P3 (refill/cap/SQLite), M1–M4,
U2–U6: unscheduled per audit unless owner directs.

Status: S0-S7+Spike landed (PRs #125 intake, #126 scanner, #127 U1, #128 E2, #129 E3, #130 E1, #131 S2, #132 S3-deny, #133 spike), F1 promoted 0.8.0; GLM whole-epic final review pending at promotion; epic-to-main PR pending owner merge/tag (owner pre-step: protect-main ruleset must exist before epic merge or pr-merge refuses default merges by design).
