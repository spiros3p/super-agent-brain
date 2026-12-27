---
name: project-skill-picker
description: >
  Pick skills for a new project from the home lite index descriptions,
  grouped as a flow. Remote skills stay remote: full SKILL.md files are
  fetched only on the two escalation triggers. Recommend-only: no writes,
  no pulls, no enabling.
version: 2.0.0
author: manual
license: MIT
---

# Project Skill Picker

Select which skills from the home index fit a new project. Recommend-only. No config writes, no copies, no pulls, no enabling. The home index is a lite list of names, descriptions, and locators — this skill reads descriptions, not skill bodies, except on the two escalation triggers.

## When to Use

- User explicitly asks which skills fit a new project ("which skills for this project", "pick skills for <project>").
- Explicit invoke only. Never run unasked, never attach to project setup automatically.
- Don't use for: materializing skills into a project (that is `project-agent-skills-onboard`), maintaining the index (that is `skill-directory-sync`), or general skill search outside a project.

## Prerequisites

- Skill index: `~/.agents/SKILL_DIRECTORY.md` if present, otherwise fallback to the workspace-bundled `.agents/SKILL_DIRECTORY.md`, read fresh each run (no cache).
- Row format (primary): Markdown table row `| <origin> | <skill> | <short description> | <locator> |` under header `| Origin | Skill | Description | Locator |` plus separator row. Skip the title, explanation, policy section, `Format:` line, the blank line after it, and the header/separator rows. Split data rows on `|` into origin/skill/description/locator (trim whitespace). Fallback (legacy CSV): only for existing home `~/.agents/SKILL_DIRECTORY.md` files in the old format — `<origin>, <skill>, <short description>, <locator>`, split on commas into exactly 4 fields. If a legacy row splits into more than 4 fields, take the first field as origin, the last as locator, and join the middle as the description (descriptions are comma-free by convention, so this is rare and means a malformed row — report it).
- Locator kinds: `https://github.com/...` = remote (content upstream); `~/.agents/skills/<name>` = locally-owned (content on this machine).
- A project description from the user (goals, stack, deliverables). If missing, ask for it first, then proceed. Never guess from repo state.

## Procedure

1. Get project description and work shape. Completion: 1+ sentences of goals/stack/deliverables plus a rough work-shape answer in hand.
   - Missing description: ask the user. Do not guess from repo state.
   - Missing work shape: ask one follow-up exchange covering it: greenfield build, feature work on existing code, bug-fix/maintenance-heavy, or large unscoped effort. Skills fit situations, not just stacks (a bug-heavy project wants diagnosis and triage skills a greenfield one never touches).
   - If the user skips the question, proceed on description alone and say the flow view is stack-based only.
2. Load index. Completion: data rows isolated, header and policy section skipped.
3. Directory pass. Completion: shortlist of all plausible skills, ranked by fit, no cap.
   - Match project needs AND the stated work shape against the short-description field only.
   - Include every plausible match regardless of count. No fixed top-N.
   - Do not fetch any SKILL.md in this step. Token saving beats certainty here.
3b. Coverage sweep. Completion: every project track owns a pick or a written exclusion.
   - Derive tracks from the project description (e.g. build, UI feel/polish, SEO, content, docs/process, automation, ops/monitoring).
   - Re-scan the short-description field per track with alternate keywords (feel/polish/interaction for UI; audit/monitor/measure for ops; calendar/write for content; migrate/deprecate for upkeep).
   - Include each new hit, or log it as excluded with a one-line reason. A track with neither pick nor exclusion is a miss, not a decision.
4. Escalate to full-file reads only on these two triggers. Completion: each read justified by (a) or (b).
   - (a) Overlap: 2+ shortlisted skills overlap in purpose. Read both to compare, then keep the better fit; on equal fit prefer the lighter-weight skill (single-purpose beats whole-repo scan).
   - (b) Low confidence: single top candidate but the directory description too thin to confirm. Read its file to confirm.
   - How to read: remote row → fetch `https://raw.githubusercontent.com/<owner>/<repo>/main/<path>/SKILL.md` (derive from the locator URL; if the locator branch is not `main`, use it); bare-repo locator → the repo-root `SKILL.md`; local row → read `~/.agents/skills/<name>/SKILL.md` (a missing local file means the content is not on this machine — report it and treat the row as unconfirmed, never as recommended).
   - No other reads. Never pre-read files "just in case".
5. Assemble the flow view. Completion: recommendations grouped into flow roles, every edge evidenced.
   - Group the shortlist from description wording only: On-ramps (generate or triage incoming work: audits, diagnosis, triage), Main chain (carry the build: plan/spec, implement, test, review, deploy), Standalone/support (reference, docs, teaching, routers).
   - Draw a chain arrow between two recommendations only when one description names the other's output or stage. No invented edges: descriptions that do not imply order stay unchained.
   - Surface preconditions: any recommended `setup-*` or router skill goes first in its group, labelled "run first".
   - Tag heavyweight picks (whole-repo audits, large multi-phase planning skills) with "save for when worth it".
6. Emit grouped output. Completion: recommendation list, flow view, excluded list, optional duplicates note, nothing else.
   - Section 1, Recommended: one line per skill: `<skill> — <locator> — <one-sentence reason tied to project need>`.
   - Section 2, Flow view: the groups from step 5, chains as `a → b`, preconditions and heavyweight tags inline.
   - Excluded: one line per plausible-but-dropped skill: `<skill> — <one-line reason>`. Every step-3b exclusion lands here; nothing plausible vanishes silently.
   - Section 3, Duplicates note: only when step 4's compare revealed a near-identical pair (same job, interchangeable files). Name both, suggest the user remove one after onboarding (removal happens in the onboard cleanup pass, not here). Tie-break: recommend the more complete/current file.
   - Zero fits: report "none found" only. No skill-creator pitch, no install suggestion.

## Pitfalls

- The index header (title, explanation, policy section, `Format:` line, blank line, and Markdown table header/separator rows) is not data. Never match against it.
- Locator semantics: a row with a GitHub URL locator has no content on this machine — treat its description as the only local truth until an escalation read fetches it.
- `local (was <repo>)` origin rows are locally-owned copies whose upstream source vanished; their description may be stale. Flag any such row that reaches the shortlist so the user knows a pull cannot refresh it.
- Overlapping domain clusters in the index are resolved in step 4 (a) compares, never by guessing.
- Flow view is description-derived only. Never fetch extra files to build chains.
- Work shape beats stack for on-ramp picks: a "Python service" description with bug-heavy shape wants diagnosis skills, not scaffolding skills.

## Verification

- No SKILL.md read outside trigger (a) or (b). Each read named with its trigger in the working notes.
- Every project track from step 3b ends recommended or excluded; no track left unmentioned.
- Every recommended skill traces to a project need or work-shape fact stated in the Section 1 reasons.
- Every flow-view chain edge traces to wording in the two descriptions it connects.
- Duplicates note present only with a file-compared pair, both names listed.
- Test prompts (qualitative review):
  1. "Web + mobile PWA frontend application; greenfield build" — expect the frontend framework chain plus browser QA onboarded; SEO track optional per project.
  2. "Headless CMS / backend API with Redis cache, bug-heavy maintenance week" — expect diagnose/investigate on-ramps and the backend core chain, not scaffolding skills.
  3. "Workflow automation service replacing legacy jobs; feature work on existing code" — expect the minimal core chain plus migration-flavoured picks.
  4. "Marine biology field survey plan, no software involved" — expect "none found".
