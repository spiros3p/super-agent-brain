# REVIEW.md - Review policy (orchestrator side)

One home for review policy. Reviewer procedure/output format: `.agents/skills/ponytail-review/SKILL.md` §4.

## Reviewer selection

- Reviewer: external `review` lane, then `review-fallback` chain. Never `build`, never `architect`.
- Reviewer model family must differ from builder model family. Rationale: `DECISIONS/ADR-005-reviewer-diversity.md` (locked).
- Wrapper-bound verdict (C5, ADR-016 as amended): the runner records the ticket head at review dispatch, keeps the ticket branch checked out, and injects the merge-base..head diff into the review prompt (cap 61440 bytes; truncated -> explicit marker + complete file list). Reviewer returns status + findings only.
- Outcome-bound merge (E7): owner merges only PRs whose runner evidence (`sabo log <id>`) shows verify=`pass` + review=`approved` bound to the pushed head SHA. CI rollup and GitHub rulesets are not merge blockers (doctor: ruleset WARN-informational). PR-only merging stands; no auto-merge path.
- Verdict marker (machine-read): the runner's review spawn must end output with exactly `SABO_RESULT status=approved` / `status=rejected` as the last non-empty line (padding-strict); the runner binds the verdict to the head recorded at dispatch (head moved or tree mutated mid-review -> `unverified`). Outcome vocabulary in task state: `approved` / `rejected` / `unverified`. Plan-lane tree-digest integrity (porcelain + tracked-diff) runs with the verdict check.
- Per-run outcomes: runner journals every spawn/verify/review/finalize as a `runs` row (evidence JSON) in the state DB; task row carries final `verify`/`review`/`pushed_sha`/`pr_url`. Read via `sabo log <id>` / `sabo status`.
- Named CI checks: informational only since step 8a; CI green does not gate owner merge (runner verify+review evidence does).
- Every PR opened by the runner carries verify/review/pushed/PR in its result line (`sabo log`); rejected findings return to the build session for repair (max 2 rounds) before any `done`.
- Every open PR enters `review` before new `build` work in repo.
- Review lane ALWAYS uses the ponytail-review skill (`.agents/skills/ponytail-review/SKILL.md` §4) as its review procedure; every review-lane dispatch brief loads it and follows its §4 output contract.

## Scoped review

- Every review-lane task reviews against frozen mandate scope. Brief carries an anchored `Scope: <service> <file>` line anywhere + acceptance criteria (orchestrator-authored, frozen at build dispatch; builder may only propose change).
- Reviewer output contract (`Spec:` lead, finding groups, always carry `Out of scope:`/`Regressions:`, `Scope:` trailer): `.agents/skills/ponytail-review/SKILL.md` §4. Out-of-scope changes/uncaught regressions = Must fix by default.
- Orchestrator = rollback authority: revert offending hunks only; revert whole PR only when core purpose out of scope. Post reviewer's `Scope:`/`Out of scope:`/`Regressions:` lines verbatim as one PR comment; add `Scope override: <reason>` when overriding.

## Provenance footer

- Every PR body created by the runner notes `verify=pass review=<state> pushed=<sha>` plus task id; reviewer identity is in `sabo log` run evidence.
- Owner merges (PR-only through v1); never merge to `production` as agent. Default-branch PRs merge on E7 evidence (above), no ruleset required.

## Role scope gate (deleted step 8a)

- The path-scope gate and its verdict ledger are deleted (v1 step 8a governance strip). Scope discipline lives in briefs + the review-lane diff check. Historical rationale: `DECISIONS/ADR-011-website-roles-and-lifecycle.md` (locked; see its v1 step 8a amendment).

## Method

- Review lane always reviews with `.agents/skills/ponytail-review/SKILL.md` (§4 procedure + output contract loaded by every review-lane dispatch brief); findings go to `build` as fix work, orchestrator merges.
- Merge `dev` PRs only after `AUTONOMY.md` L2-dev gates pass (loop: `ORCHESTRATOR.md` §The operating loop).
