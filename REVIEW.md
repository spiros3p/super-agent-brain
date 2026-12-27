# REVIEW.md - Review policy (orchestrator side)

One home for review policy. Reviewer procedure/output format: `.agents/skills/ponytail-review/SKILL.md` §4.

## Reviewer selection

- Reviewer: external `review` lane, then `review-fallback` chain. Never `build`, never `architect`.
- Reviewer model family must differ from builder model family. Rationale: `DECISIONS/ADR-005-reviewer-diversity.md` (locked).
- Outcome-bound merge: `scripts/pr-merge.sh` requires a green `statusCheckRollup` (SKIPPED counts green) and an `ok` row in `<state>/review-outcomes.tsv` bound to ticket + PR head SHA, written by `scripts/opencode-exec.sh` after a successful review-lane run; the stamped reviewer model is that row's model. Legacy reviews without an outcome row refuse.
- Every open PR enters `review` before new `build` work in repo.
- Review lane ALWAYS uses the ponytail-review skill (`.agents/skills/ponytail-review/SKILL.md` §4) as its review procedure; every review-lane dispatch brief loads it and follows its §4 output contract.

## Scoped review

- Every review-lane task reviews against frozen mandate scope. Brief opens with anchored `Scope: <service> <file>` line + acceptance criteria (orchestrator-authored, frozen at build dispatch; builder may only propose change). `scripts/opencode-exec.sh` refuses review-lane briefs without anchored line.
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
