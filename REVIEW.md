# REVIEW.md - Review policy (orchestrator side)

One home for review policy. Reviewer procedure and output format: `.agents/skills/ponytail-review/SKILL.md` §4.

## Reviewer selection

- Reviewer: external `review` lane, then `review-fallback` chain. Never `build`, never `architect`.
- Reviewer model family must differ from builder model family. Rationale: `DECISIONS/ADR-005-reviewer-diversity.md` (locked).
- Every open PR enters `review` before new `build` work in that repo.

## Scoped review

- Every review-lane task reviews against the frozen mandate scope. Brief opens with anchored `Scope: <service> <file>` line plus acceptance criteria (orchestrator-authored, frozen at build dispatch; builder may only propose a change). `scripts/opencode-exec.sh` refuses any review-lane brief without that anchored line.
- Reviewer output contract (`Spec:` lead, finding groups, `Out of scope:`/`Regressions:` always carried, `Scope:` trailer): `.agents/skills/ponytail-review/SKILL.md` §4. Out-of-scope changes and uncaught regressions are Must fix by default.
- Orchestrator is rollback authority: revert offending hunks only; whole PR only when its core purpose is out of scope. Post reviewer's `Scope:`/`Out of scope:`/`Regressions:` lines verbatim as one PR comment; add `Scope override: <reason>` when overriding.

## Provenance footer

- Every PR body carries fail-closed `## Agents & models` footer created by `scripts/pr-create.sh`, including `- Role: build|designer|tester` (`--role`); brain-only PRs use `--builder-dsh` and `scripts/brain-builder-scope.sh`.
- `scripts/check-pr-provenance.sh` audits merged PRs. `scripts/pr-merge.sh` stamps reviewer at merge; refuses `production` base and bases outside `PR_MERGE_ALLOWED_BASES` (default `dev`).

## Role scope gate

- Rationale: `DECISIONS/ADR-011-website-roles-and-lifecycle.md` (locked). Mechanics: `scripts/role-scope.sh`.
- Committed `.opencode-scope.json` per repo, read from base ref. Every role fails closed without valid config (template exception: `"platform": true` with empty `build_forbidden`). `.opencode-scope.json` always forbidden in a PR diff.
- Build may not touch `build_forbidden` test paths without path-bound audit-confirmed `test-bug` verdict recorded by `scripts/record-verdict.sh` in `<state>/verdicts.tsv`.
- `- Role:` lane-derived at create, required at merge/audit. Enforced at create (`pr-create.sh`), audit (`check-pr-provenance.sh`), merge (`pr-merge.sh`) via `scripts/role-scope.sh`. Policy layer: briefs + review-lane diff check.

## Method

- Platform brain PRs reviewed with `.agents/skills/ponytail-review/SKILL.md`; findings go to `build` as fix work, then orchestrator merges.
- Merge `dev` PRs only after `AUTONOMY.md` L2-dev gates pass (loop: `ORCHESTRATOR.md` §The operating loop).
