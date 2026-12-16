# ADR-011 - Website delivery roles, scope enforcement, lifecycle, and governance

**Status**: accepted
**Date**: 2026-12-16
**Related**: ADR-005, ADR-006, ADR-009, ADR-010, `scripts/role-scope.sh`, `.agents/skills/project-lifecycle/SKILL.md`

**Context**: Website forks need role separation (design vs code vs tests), stage gates that stop agents from rushing ahead, mechanical scope enforcement instead of trust, and owner-held production gates with auditable access.

**Decision**:

1. **Roles and lanes**:
   - `build` lane: routine implementation/fixes/config/vendor/docs/CI/platform. Implements designer output; copies tokens into source.
   - `designer` lane (`designer`/`designer-fallback`, editing `build` agent, model cloned from build defaults): exclusive `--task-class design`, local-only, parity-registered in `ROUTING.md` and checked by `scripts/check-model-routing.sh`. Writes ZERO code/HTML; writes only `design/**` (asset briefs live under `design/`; code/HTML extensions are denied even there). Per current stage: blueprints (purpose, SEO per locale, sections/components, content slots with translation keys, images + alt + licensing, form fields + destinations, responsive/state notes), JSON tokens, mockups where tooling allows, asset brief. Designer fidelity pass against tester screenshots.
   - `tester` lane (`tester`/`tester-fallback`, editing `build` agent, cloned defaults): exclusive `--task-class test` (removed from build mapping), local-only, parity-registered. Only role that creates/edits/deletes tests, test config, fixtures, snapshots. Default suite: slim Playwright e2e (critical journeys, forms, primary-language completeness, language switching, SEO assertions meta/hreflang/sitemap/schema, perf smoke). Unit tests only when the stage spec justifies pure logic. Accessibility excluded by owner decision.
   - Pipeline: build -> tester -> review -> merge.
   - Bug routing: code bug -> build fixes code, test untouched. Suspected test bug -> tester writes evidence packet; orchestrator spawns audits-lane second opinion; only audit-confirmed test bugs are edited by tester, recorded on the ticket/PR.
   - `scripts/dispatch-guard.sh` and `scripts/opencode-exec.sh` enforce designer/designer-class and tester/test-class exclusivity both directions.
2. **Provenance and mechanical scope gate**:
   - Every PR footer carries `- Role: build|designer|tester` (absent is refused at merge/audit; `pr-create.sh` derives it from `OPENCODE_LANE` and refuses a disagreeing `--role`).
   - Each repo carries committed `.opencode-scope.json` with `designer`, `tester`, and `build_forbidden` path globs, read from the BASE ref at create/merge/audit (never the PR head, never the platform root). Template ships `templates/opencode-scope.json`; forks copy and extend `build_forbidden`. `.opencode-scope.json` itself is always forbidden in a PR diff.
   - Every role fails closed when the config is missing or invalid. Build may not touch `build_forbidden` paths unless `scripts/record-verdict.sh` recorded a path-bound verdict row (`verdict=test-bug`, audit_ref matching an `audits`/`research` dispatch row for the ticket, glob, note) in `<state>/verdicts.tsv`. Gate introduction: a repo whose base has no `.opencode-scope.json` yet fails the gate closed; the first gate-introducing PR is owner-merged directly (recorded on the PR), after which fail-closed applies to every PR. Audit exemption is narrow: explicit HTTP 404 for the base config, diff limited to `.opencode-scope.json` plus brain markdown, regular modes only, under the 3000-file cap; no tool path creates such a PR (`pr-create.sh` refuses), so the owner creates it manually with a footer. The template repo ships `build_forbidden: []` with `"platform": true` because platform tests are not role-split. Verdicts are ticket+path scoped (not PR/head-SHA scoped): one audited verdict clears that path glob for that ticket's PRs, and the writer refuses globs whose first segment (or first character, for root globs) is a wildcard. Role-line limits (recorded): designer/tester are lane-checked at merge (latest builder-lane dispatch) and at audit (any matching lane dispatch, since audit is historical); `build` is exempt from the lane check because build is the pipeline default lane and `build_forbidden` + ticket-in-log still bind it. The `<state>` dir must be orchestrator-writable only; if an executor sandbox can write it, the gate downgrades to policy until platform infra excludes it. Env overrides (`ROLE_SCOPE_CONFIG`, `OPENCODE_EXEC_STATE`) are honored only under `ROLE_SCOPE_ALLOW_TESTS=1` (offline test harness).
   - Enforcement at `scripts/pr-create.sh` (create-time), `scripts/check-pr-provenance.sh` (merged audit), and `scripts/pr-merge.sh` (merge-time), backed by `scripts/role-scope.sh`. Policy layer: briefs + review-lane diff check.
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
6. **Review**: external `review` lane, different model family (ADR-005); PR footer `## Agents & models` fail-closed; platform brain PRs reviewed with `.agents/skills/ponytail-review/SKILL.md`; findings go to build as fix work, then orchestrator merges `dev`.

**Consequences**: Designer and tester cannot silently widen scope; test ownership is mechanically gated at create/merge/audit except the verdict ledger, which lives in executor-writable state and is therefore policy-level until state moves outside executor-writable roots (recorded residual); stage advancement is owner-gated and evidenced; production credentials never reach editing executors.

**Fallbacks**: if Sveltia/CMS fallback fires, role/scope rules still apply (CMS config is build-owned unless a stage spec says otherwise). If a fork needs a different role split, it records a fork ADR-lite and updates `.opencode-scope.json` in a reviewed PR.
