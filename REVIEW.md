# REVIEW.md - Review policy (orchestrator side)

One home for review policy. Reviewer procedure/output format: `.agents/skills/ponytail-review/SKILL.md` §4.

## Reviewer selection

- Reviewer: external `review` lane, then `review-fallback` chain. Never `build`, never `architect`.
- Reviewer model family must differ from builder model family. Rationale: `DECISIONS/ADR-005-reviewer-diversity.md` (locked).
- Wrapper-bound verdict (C5, ADR-016 as amended): the wrapper records the ticket head at review dispatch (`runs/<slug>__<ticket>/review-bound-head`), checks out the ticket branch, and injects the recorded-base..head diff into the review brief (cap 61440 bytes; truncated -> explicit marker + complete file list). Reviewer returns status + findings only.
- Outcome-bound merge (E7): `scripts/pr-merge.sh` requires an `ok` row in `<state>/review-outcomes.tsv` bound to ticket + PR head SHA (latest row wins) AND local verify evidence at that exact head (dispatch-outcomes rc=0 row + `verify=pass` in `<state>/verify-outcomes.tsv`). CI rollup and GitHub rulesets are no longer merge blockers (doctor: ruleset WARN-informational). PR-only merging stands; no auto-merge path.
- Verdict marker (machine-read): review lanes (`review|review-fallback`, local only) tee child output to `<state>/runs/<queue_slug(repo)>__<ticket>/review-output.txt` (0600). New captures end with exactly `SABO_RESULT status=approved` / `status=rejected` as the last non-empty line; wrapper binds to the dispatch head (moved mid-review -> `unverified`/`head-moved`). `approved` -> `ok` row (`evidence_class=wrapper-bound`); `rejected` -> `rejected` row (dispatch rc stays 0). Legacy captures (`status=... head=<40hex>` + `SABO_FILES` block, `evidence_class=marker`/`files-*`) still parse read-only for historical rows; readers tolerate 7/8-column rows. Missing/malformed marker or rc!=0 -> `unverified` row (classes {missing, malformed, mismatch, rc-nonzero, head-moved, missing-bound}; `missing-bound`/`head-moved` override `rc-nonzero`), FAIL naming class, rc0 becomes 1. Latest row wins (ADR-016 revocation). Outcome vocabulary is exactly {ok, rejected, unverified}. S1 plan integrity runs before marker logic.
- Per-run outcomes: `opencode-exec.sh` appends one row per run (all lanes) to `<state>/dispatch-outcomes.tsv` (`ts_epoch ts_iso ticket lane repo rc head_sha`; rc = FINAL wrapper rc; head captured pre-restore) and, when a verify gate ran, one row to `<state>/verify-outcomes.tsv` (`ts_epoch ts_iso ticket repo lane head_sha verify`) binding step-3 verify to the dispatch's final head. Consumer: `dispatch-guard.sh --batch` requires a rc=0 `smoke` outcome <24h.
- Named CI checks (`PR_MERGE_REQUIRED_CHECKS`): informational only since step 8a; `prgate_ci_green` no longer gates merges.
- Every open PR enters `review` before new `build` work in repo.
- Review lane ALWAYS uses the ponytail-review skill (`.agents/skills/ponytail-review/SKILL.md` §4) as its review procedure; every review-lane dispatch brief loads it and follows its §4 output contract.

## Scoped review

- Every review-lane task reviews against frozen mandate scope. Brief carries an anchored `Scope: <service> <file>` line anywhere + acceptance criteria (orchestrator-authored, frozen at build dispatch; builder may only propose change). `scripts/opencode-exec.sh` refuses review-lane briefs without anchored line.
- Reviewer output contract (`Spec:` lead, finding groups, always carry `Out of scope:`/`Regressions:`, `Scope:` trailer): `.agents/skills/ponytail-review/SKILL.md` §4. Out-of-scope changes/uncaught regressions = Must fix by default.
- Orchestrator = rollback authority: revert offending hunks only; revert whole PR only when core purpose out of scope. Post reviewer's `Scope:`/`Out of scope:`/`Regressions:` lines verbatim as one PR comment; add `Scope override: <reason>` when overriding.

## Provenance footer

- Every PR body carries fail-closed `## Agents & models` footer created by `scripts/pr-create.sh`, incl. `- Role: build|designer|tester` (`--role`, lane-derived at create, required at merge); brain-only PRs use `--builder-dsh`.
- `scripts/pr-merge.sh` stamps reviewer at merge; refuses `production` base + non-default bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`); default-branch PRs merge on E7 evidence (above), no ruleset required.

## Role scope gate (deleted step 8a)

- The path-scope gate and its verdict ledger are deleted (v1 step 8a governance strip). `- Role:` remains a stamp-validity check only (build|designer|tester, lane-derived at create, required at merge). Scope discipline lives in briefs + the review-lane diff check. Historical rationale: `DECISIONS/ADR-011-website-roles-and-lifecycle.md` (locked, unchanged).

## Method

- Review lane always reviews with `.agents/skills/ponytail-review/SKILL.md` (§4 procedure + output contract loaded by every review-lane dispatch brief); findings go to `build` as fix work, orchestrator merges.
- Merge `dev` PRs only after `AUTONOMY.md` L2-dev gates pass (loop: `ORCHESTRATOR.md` §The operating loop).
