# REVIEW.md - Review policy (orchestrator side)

One home for review policy. Reviewer procedure/output format: `.agents/skills/ponytail-review/SKILL.md` §4.

## Reviewer selection

- Reviewer: external `review` lane, then `review-fallback` chain. Never `build`, never `architect`.
- Reviewer model family must differ from builder model family. Rationale: `DECISIONS/ADR-005-reviewer-diversity.md` (locked).
- As-run reviewer check (S3): `scripts/check-review-model.sh` records which model actually served the review session (ephemeral per-run since P2-2: fresh DB per dispatch, pre-max 0 — window slice covers the whole fresh DB; session-DB evidence sliced by pre-spawn anchor — PRAGMA-detected integer `seq`/`id`/rowid — + run window, time via `time_created` column else `data.time`) into `<state>/review-model-checks.tsv` (latest row per ticket+head wins). `pr-merge.sh` stamps the as-run model on verdict `ok`, stamps `<model> (unverified)` on `unknown` (no usable evidence — honest default, never a silent pass), and **refuses merge on `mismatch`** (served model ≠ configured lane model).
- Outcome-bound merge: `scripts/pr-merge.sh` requires a green `statusCheckRollup` (SKIPPED counts green, unless named required — see below) and an `ok` row in `<state>/review-outcomes.tsv` bound to ticket + PR head SHA, written by `scripts/opencode-exec.sh` after a successful review-lane run; the stamped reviewer model is that row's model. Legacy reviews without an outcome row refuse.
- Verdict marker (machine-read, S2): review lanes (`review|review-fallback`, local only) tee child output to `<state>/runs/<queue_slug(repo)>__<ticket>/review-output.txt` (0600). Last non-empty line must be exactly `SABO_RESULT status=approved head=<40hex>` or `SABO_RESULT status=rejected head=<40hex>`, head = HEAD at completion (pre-restore). `approved`+match+rc0 → `ok` row. `rejected`+match+rc0 → `rejected` row (dispatch rc stays 0, WARN printed; `prgate_review_outcome` only accepts `ok`, so rejected naturally refuses merge). Structured verdict (P2-3): immediately before the marker, `SABO_FILES <n>` + exactly n `SABO_FILE <path>` lines declare the reviewed diff set; validated at outcome-write by exact set equality vs `git diff --name-status -z --find-renames <merge-base(recorded base, head)> <head>` (R/C destination, deletions included, sorted unique). Missing block → `files-missing` (legacy marker-only output included); bad count, duplicate or malformed paths (absolute, `..` segment, backslash, empty, leading/trailing space, CR) → `files-count`; set ≠ diff set or diff uncomputable → `files-mismatch`; all → `unverified` row, FAIL naming class, rc0 becomes 1; rejected+invalid block → unverified, not rejected. Rows carry an 8th column `evidence_class` (`DECISIONS/ADR-016-merge-evidence-verdicts.md`): `marker` on ok/rejected rows; 7-column legacy rows read with the class empty. Missing/malformed/not-last marker, head mismatch, files-block defects, or rc!=0 → `unverified` row with `evidence_class` in {missing, malformed, mismatch, rc-nonzero, files-missing, files-count, files-mismatch} (rc-nonzero whenever child rc!=0 regardless of marker; unreadable capture folds into missing), FAIL naming class, rc0 becomes 1, capture content never echoed. Latest row wins (ADR-016 revocation): a later `unverified`/`rejected` row supersedes an earlier `ok` for the same ticket+head — merge accepts only latest=`ok`, so recovery needs a fresh review landing `ok`. Outcome vocabulary is exactly {ok, rejected, unverified}. S1 plan integrity check runs before marker logic. Build/other lanes: no capture, no marker needed.
- Per-run outcomes (S2): `opencode-exec.sh` appends one row per run (all lanes) to `<state>/dispatch-outcomes.tsv` (`ts_epoch ts_iso ticket lane repo rc head_sha`; repo = dispatch-log col10 derivation; rc = FINAL wrapper rc incl. scripted-commit mapping 21/22/23/24 + restore failure; head captured pre-restore). Local-only: `opencode-exec.sh` is the sole outcome-row writer. Consumers fail closed on these rows only: `dispatch-guard.sh --batch` requires a rc=0 `smoke` outcome <24h (repo match when stamped) — pre-S2 dispatch-log-only smoke rows no longer unlock `--batch` (rerun smoke); `orchestrator-governor.sh` merge/transport requires a rc=0 `build|build-fallback` outcome row.
- Named CI checks (S2): `PR_MERGE_REQUIRED_CHECKS` in `scripts/workspace.conf` commented form (`# PR_MERGE_REQUIRED_CHECKS=a,b`) — non-empty env wins, empty/whitespace env falls back to `workspace.conf`; every listed context (`pr-gate.sh` `prgate_ci_green`) must be present with conclusion SUCCESS (SKIPPED/NEUTRAL/absent refuse). Legacy any-green predicate only when env unset AND conf empty/absent (effective value empty after fallback; SUCCESS/NEUTRAL/SKIPPED green).
- Every open PR enters `review` before new `build` work in repo.
- Review lane ALWAYS uses the ponytail-review skill (`.agents/skills/ponytail-review/SKILL.md` §4) as its review procedure; every review-lane dispatch brief loads it and follows its §4 output contract.

## Scoped review

- Every review-lane task reviews against frozen mandate scope. Brief carries an anchored `Scope: <service> <file>` line anywhere + acceptance criteria (orchestrator-authored, frozen at build dispatch; builder may only propose change). `scripts/opencode-exec.sh` refuses review-lane briefs without anchored line.
- Reviewer output contract (`Spec:` lead, finding groups, always carry `Out of scope:`/`Regressions:`, `Scope:` trailer): `.agents/skills/ponytail-review/SKILL.md` §4. Out-of-scope changes/uncaught regressions = Must fix by default.
- Orchestrator = rollback authority: revert offending hunks only; revert whole PR only when core purpose out of scope. Post reviewer's `Scope:`/`Out of scope:`/`Regressions:` lines verbatim as one PR comment; add `Scope override: <reason>` when overriding.

## Provenance footer

- Every PR body carries fail-closed `## Agents & models` footer created by `scripts/pr-create.sh`, incl. `- Role: build|designer|tester` (`--role`); brain-only PRs use `--builder-dsh` + `scripts/brain-builder-scope.sh`.
- `scripts/check-pr-provenance.sh` audits merged PRs. `scripts/pr-merge.sh` stamps reviewer at merge; refuses `production` base + bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`).

## Role scope gate

- Rationale: `DECISIONS/ADR-011-website-roles-and-lifecycle.md` (locked). Mechanics: `scripts/role-scope.sh`.
- Committed `.opencode-scope.json` per repo, read from base ref. Every role fails closed without valid config (template exception: `"platform": true`, empty `build_forbidden`). `.opencode-scope.json` always forbidden in PR diff.
- Build may not touch `build_forbidden` test paths without path-bound audit-confirmed `test-bug` verdict recorded by `scripts/record-verdict.sh` in `<state>/verdicts.tsv`.
- `- Role:` lane-derived at create, required at merge/audit. Enforced at create (`pr-create.sh`), audit (`check-pr-provenance.sh`), merge (`pr-merge.sh`) via `scripts/role-scope.sh`. Policy layer: briefs + review-lane diff check.

## Method

- Review lane always reviews with `.agents/skills/ponytail-review/SKILL.md` (§4 procedure + output contract loaded by every review-lane dispatch brief); findings go to `build` as fix work, orchestrator merges.
- Merge `dev` PRs only after `AUTONOMY.md` L2-dev gates pass (loop: `ORCHESTRATOR.md` §The operating loop).
