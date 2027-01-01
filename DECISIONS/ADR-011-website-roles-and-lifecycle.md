# ADR-011 - Website delivery roles, scope enforcement, lifecycle, and governance

**Status**: accepted (amended)
**Date**: 2026-12-16
**Related**: ADR-005, ADR-006, ADR-009, ADR-010, `.agents/skills/project-lifecycle/SKILL.md`

**Amendment (v1 step 8a)**: the role-scope gate is deleted; role/path-scope enforcement is now briefs + the wrapper-bound review diff check (`REVIEW.md` §Role scope gate). Governance (§5 below) and the website lifecycle (§3, `templates/` + `.agents/skills/project-lifecycle/SKILL.md`) stay live. Decision text below is updated accordingly.

**Context**: Website forks need role separation (design vs code vs tests), stage gates that stop agents from rushing ahead, explicit scope discipline instead of trust, and owner-held production gates with auditable access.

**Decision**:

1. **Roles and lanes**:
   - `build` lane: routine implementation/fixes/config/vendor/docs/CI/platform. Implements designer output; copies tokens into source.
   - `designer` lane (`designer`/`designer-fallback`, editing `build` agent, model cloned from build defaults): exclusive `--task-class design`, local-only, parity-registered in `ROUTING.md` and checked by `scripts/check-model-routing.sh`. Writes ZERO code/HTML; writes only `design/**` (asset briefs live under `design/`; code/HTML extensions are denied even there). Per current stage: blueprints (purpose, SEO per locale, sections/components, content slots with translation keys, images + alt + licensing, form fields + destinations, responsive/state notes), JSON tokens, mockups where tooling allows, asset brief. Designer fidelity pass against tester screenshots.
   - `tester` lane (`tester`/`tester-fallback`, editing `build` agent, cloned defaults): exclusive `--task-class test` (removed from build mapping), local-only, parity-registered. Only role that creates/edits/deletes tests, test config, fixtures, snapshots. Default suite: slim Playwright e2e (critical journeys, forms, primary-language completeness, language switching, SEO assertions meta/hreflang/sitemap/schema, perf smoke). Unit tests only when the stage spec justifies pure logic. Accessibility excluded by owner decision.
   - Pipeline: build -> tester -> review -> merge.
   - Bug routing: code bug -> build fixes code, test untouched. Suspected test bug -> tester writes evidence packet; orchestrator spawns audits-lane second opinion; only audit-confirmed test bugs are edited by tester, recorded on the ticket/PR.
   - Designer/designer-class and tester/test-class exclusivity both directions is brief + review-diff discipline (no script gate since v1 step 8a).
2. **Provenance and scope discipline**:
   - Every brief/PR carries `- Role: build|designer|tester`; the reviewer checks it against the lane and the diff (no script derivation/refusal since v1 step 8a).
   - Path scope per role is stated in the brief: designer `design/**` only (zero code/HTML); tester tests/test config/fixtures/snapshots only; build neither, except audited test-bug evidence (see bug routing above). `.opencode-scope.json` (template `templates/opencode-scope.json`) may record the split in a fork but is not read by any script gate since v1 step 8a; `.opencode-scope.json` itself stays out of PR diffs.
   - Test-bug verdicts stay evidence on the ticket/PR (tester evidence packet + audits-lane second opinion); there is no verdict ledger script since v1 step 8a.
   - Enforcement: briefs + wrapper-bound review diff check (reviewer receives the merge-base..head diff). No create/merge/audit script gate since v1 step 8a.
3. **Lifecycle and stage gates** (`.agents/skills/project-lifecycle/SKILL.md`, `templates/`):
   - No scaffold before owner-approved demand spec + stage roadmap.
   - Scaffold the current stage only.
   - Stage roadmap carries a status block (current stage, status, approval evidence link).
   - One ticket per stage carries the approval record; a stage ends with a preview deploy + approval evidence on the ticket.
   - New stage/version starts only on owner explicit say-so; agent may recommend only when asked.
   - Stage-triggered decision rows (payments/Stripe hosted candidate, SMS, calendar sync, site search) fire only when a stage touches them; none built now.
   - Designer outputs under `design/` in the fork; build copies tokens to source. Tester owns test config/fixtures/snapshots in scope schema. Screenshots exchanged via gitignored per-ticket state dir. Previews noindex.
4. **Fork repo model**:
   - `production` = Pages production branch; owner-only promotion from `dev`.
   - `dev` = repo default and integration branch; agent pipeline merges, Pages previews, CMS publish branch during dev. At launch it flips to `production` as a recorded delegated content exception.
   - Fork init: create client site repo, register in `scripts/workspace.conf` and `.gitignore`, scaffold stage one, stamp template commit SHA in fork decision records, fork ADR-lite (`templates/fork-adr.md`). Forks frozen at template version for v1.
   - Fork `SETUP` offers recommended CHECKS subset `U1`, `U5`, `U6`, `U8`, `U12`, `U13` - all disabled by default.
   - WordPress exception decided at fork init (criteria in `templates/handover-checklist.md`). Account ownership decided in fork build (client-owned recommended in handover checklist).
5. **Governance**:
   - Agent-first development; owner holds production gates: merge/deploy approval, secret creation/custody/rotation, production account admin.
   - Agent production access is read-only, scoped: orchestrator-only custody, stored separately from executor-accessible files; inventory with scope + rotation date.
   - `build`, `designer`, and `tester` get zero production credentials; dev/staging only.
   - Readable knowledge stays current in each fork: what / where / why / fallback / processor notes.
6. **Review**: external `review` lane, different model family (ADR-005); runner PR body notes `verify=pass review=<state> pushed=<sha>` (REVIEW.md §Provenance footer); platform brain PRs reviewed with `.agents/skills/ponytail-review/SKILL.md`; findings go to build as fix work, then orchestrator merges `dev`.

**Consequences**: Designer/tester scope and test ownership are brief + wrapper-bound review-diff discipline (no script gate/verdict ledger since v1 step 8a — a reviewer miss can widen silently, recorded residual); stage advancement is owner-gated and evidenced; production credentials never reach editing executors.

**Fallbacks**: if Sveltia/CMS fallback fires, role/scope discipline still applies (CMS config is build-owned unless a stage spec says otherwise). If a fork needs a different role split, it records a fork ADR-lite and states the new split in briefs (review-diff checked).
