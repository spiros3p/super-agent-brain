---
name: project-lifecycle
description: Use for website forks. Enforces stage gates, fork init, design/build/test roles, preview evidence and versioning.
---

# project-lifecycle - Website fork stages, gates, and versioning

Answer first: every website fork moves one owner-approved stage at a time. No scaffold before an approved demand spec and stage roadmap. Scaffold the current stage only. A stage ends with a preview deploy and approval evidence on the stage ticket. A new stage or version starts only on the owner's explicit say-so.

Source: `DECISIONS/ADR-010-website-product-line.md`, `DECISIONS/ADR-011-website-roles-and-lifecycle.md`.

## Lifecycle stages

Each fork carries a stage roadmap (`<fork>/docs/stage-roadmap.md`, from `templates/stage-roadmap.md`) with a status block at the top:

```
Current stage: <N - name>
Status: planned | in-progress | preview-ready | approved | blocked
Approval evidence: <ticket/PR/comment link or none>
```

Stage sequence (default; fork may rename stages, never skip the gate):

1. **Demand spec** - owner-approved `templates/demand-spec.md`; scope, locales, pages, forms, integrations, budget, EU/gap notes.
2. **Stage roadmap** - stage list with exit criteria; owner approves.
3. **Stage scaffold** - only the current stage's routes/components/content slots/tests scaffolded.
4. **Design** - `designer` lane writes blueprint/tokens/mockup notes under `design/`; zero code/HTML.
5. **Build** - `build` lane implements, copies tokens into source, wires content slots, no tests.
6. **Test** - `tester` lane writes the default Playwright e2e suite (critical journeys, forms, primary-language completeness, language switching, SEO assertions, perf smoke); no accessibility assertions (owner excluded).
7. **Review** - external `review` lane, different model family; findings go back to build/test.
8. **Merge + preview** - merge to `dev`, preview deploy (noindex) verified, approval evidence recorded on the stage ticket.
9. **Owner stage approval** - `approved` in roadmap status block; next stage starts only on owner explicit say-so.

## Hard gates

- No scaffold before owner-approved demand spec AND stage roadmap.
- Scaffold the current stage only; later stages stay empty.
- One ticket per stage; the ticket carries the approval record and evidence link.
- Stage ends with a preview deploy + approval evidence on the ticket.
- New stage/version starts only on owner explicit say-so; the agent may recommend next steps only when asked.
- Stage-triggered decision rows (`templates/handover-checklist.md`) fire when a stage touches payments/Stripe hosted candidate, SMS, calendar sync, or site search. None are built in v1.
- Fork template version frozen for v1: fork init stamps the template commit SHA in fork decision records; upgrades are explicit owner decisions.

## Fork init (new client site repo)

1. Create the client site repo from this template. Copy `templates/` docs and `templates/opencode-scope.json` to `<fork>/.opencode-scope.json` (extend `build_forbidden` to the fork's test paths). Never add `"platform": true` in a fork (template-root only); that silently un-restricts build.
2. Register the fork in `scripts/workspace.conf` (`<dir>|<git-remote>`) and add the directory to `.gitignore`.
3. Stamp the template commit SHA in the fork's first ADR-lite record (`templates/fork-adr.md`).
4. Branch model: `production` = Pages production branch (owner-only promotion from `dev`); `dev` = repo default/integration/preview/CMS publish branch during dev. At launch, flips to `production` as a recorded delegated content exception.
5. Scaffold stage one only after the owner-approved demand spec + stage roadmap exist (`templates/demand-spec.md`, `templates/stage-roadmap.md`).
6. Fork `SETUP.md` offers the recommended CHECKS subset: `U1`, `U5`, `U6`, `U8`, `U12`, `U13` - all disabled by default until the owner enables each.
7. Decide at fork init: WordPress exception (criteria in `templates/handover-checklist.md`, only if owner demands WP). Decide at fork build: account ownership (client-owned recommended, recorded in checklist).
8. Write the fork's EU gap register from `templates/handover-checklist.md` (processors, data categories, storage/processing locations, known gaps: Resend US storage, Cloudflare global processing on self-serve, unpinned Sveltia DO, GitHub.com).

## Role rules wired here

- `designer` lane (`--task-class design`, exclusive): writes only `design/**` (asset briefs under `design/`). No code/HTML (extensions denied even under `design/**`). Blueprint fields: purpose, SEO per locale, sections/components, content slots with translation keys, images + alt + licensing, form fields + destinations, responsive/state notes; JSON tokens; mockups when tooling allows.
- `build` lane: implements designer output; copies tokens to source; never touches `build_forbidden` test paths without an audit-confirmed test-bug verdict.
- `tester` lane (`--task-class test`, exclusive): only role that creates/edits/deletes tests, test config, fixtures, snapshots. Pipeline: build -> tester -> review -> merge.
- Test bug vs code bug: code bug -> build fixes code, test untouched. Suspected test bug -> tester writes evidence packet; orchestrator spawns audits-lane second opinion; only audit-confirmed test bugs are edited by tester and recorded on ticket/PR.
- Screenshots exchanged via gitignored per-ticket state dir (`<state>/<ticket>/`), never committed. Previews noindex.
- Production read-only credentials: orchestrator-only custody, stored separate from executor-accessible files; build/designer/tester get zero production credentials.

## Stage-start checklist (orchestrator)

- [ ] Demand spec approved by owner (link).
- [ ] Stage roadmap exists; status block current.
- [ ] Current stage ticket open with approval record field.
- [ ] Previous stage ended with preview deploy + approval evidence on its ticket.
- [ ] Owner explicit say-so for this stage recorded on the ticket.
- [ ] Scope JSON present and valid in the fork.
