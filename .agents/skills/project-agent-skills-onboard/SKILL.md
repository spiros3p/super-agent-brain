---
name: project-agent-skills-onboard
description: >
  Materialize chosen skills into a target project: pull remote skills from their
  index locators at latest default-branch HEAD and copy locally-owned skills into
  the project .agents root, generate AGENTS.md with a managed skills section,
  write the project SKILL_DIRECTORY.md and .agents/SKILL_SOURCES.md provenance,
  scaffold CONTEXT/HANDOFF stubs, then run an inline redundancy cleanup pass.
  Standalone: reads the home index at ~/.agents/SKILL_DIRECTORY.md.
  Pairs with project-skill-picker.
version: 2.0.0
author: manual
license: MIT
---

# Project Agent Skills Onboard

Take a picked-skill list and make it real inside a target project. Remote skills are pulled from upstream at HEAD and recorded with their commit SHA; locally-owned skills are copied from the home tree. Recommend no more — this skill writes files, gated by an explicit plan confirmation.

## When to Use

- User explicitly asks to set up a project with chosen skills ("apply the picked skills to <project>", "onboard <project> with these skills", "set up agents for this repo").
- Explicit invoke only. Never run unasked after a picker session; offer, then wait.
- Every run ends with the redundancy cleanup pass (Procedure step 10); it always runs, first install and re-run sync alike.
- Don't use for: choosing skills (that is `project-skill-picker`), maintaining the home index (that is `skill-directory-sync`), or writing new skill content from scratch (that is `write-skill`).

## Prerequisites

- Target project root path from the user, required. Validate it exists and looks like a project root (contains any of `.git`, `package.json`, `pyproject.toml`, `Cargo.toml`, `composer.json`, `AGENTS.md`, or user confirms). No default, no guessing; when ambiguous (nested repos, monorepo), ask which root.
- Picked-skills list. If the user supplies one (pasted text, file, or named skills), use it verbatim. Otherwise run the `project-skill-picker` procedure inline first and use its Section 1 list plus Section 2 flow view. Confirm the list before writing when it was generated inline.
- Skill index: `~/.agents/SKILL_DIRECTORY.md` if present, otherwise fallback to the workspace-bundled `.agents/SKILL_DIRECTORY.md`, read fresh each run (no cache). Skip the title, explanation, policy section, and `Format:` line; every line after is a data row: `<origin>, <skill>, <short description>, <locator>`, split on commas into exactly 4 fields.
- Pull tools on this machine: `gh` (authenticated preferred) and `curl` for remote fetches, `tar` for extraction. If `gh` is unauthenticated, fall back to the public GitHub API and note the rate limit in the plan.
- Per-skill overrides, optional: a plan file (e.g. `docs/ONBOARD_PLAN.md`) may carry hand-written per-skill entries naming a picked skill and supplying any of: trigger phrases, entry conditions, produced artifact/exit state, notes, chain preconditions, session rituals. Overrides are inserted verbatim and take precedence over auto-extracted text; confirm overrides when the plan was generated inline.

## Procedure

1. Resolve inputs. Completion: project root validated, skill list in hand, every name mapped to an index row, overrides resolved.
   - Map every picked skill name to its row. A name with no row: stop, report, ask.
   - Classify each row by locator: `https://github.com/...` = remote pull; `~/.agents/skills/<name>` = local copy. Record repo, path, and kind per skill.
2. Compute the pull closure. Completion: every file to be fetched or copied is identified.
   - Locator `https://github.com/<owner>/<repo>/tree/main/<path>`: repo = `<owner>/<repo>`, skill dir = `<path>`.
   - Locator that is a bare repo URL (no `/tree/`): the skill is the repo-root `SKILL.md` (single-file skill). Pull only that file; never pull a whole repo for one skill.
   - Wrapper skills: a `SKILL.md` that links outside its own dir (relative links such as `../..`, `../../`, or a referenced sibling group dir) needs those targets too. Grep each fetched `SKILL.md` for relative links and add each referenced path to that skill's pull set. Walk transitively. For local skills, read the home copy first and walk the same links against `~/.agents/`.
3. Resolve versions. Completion: every remote skill has branch, HEAD commit SHA, and pull date (UTC).
   - `gh api repos/<repo>/commits/<branch> --jq .sha` (or the public API equivalent). The locator's branch is the pull branch; if it 404s (renamed default), resolve the current default branch and report the change.
   - One failed resolve stops the whole plan: a half-versioned project is worse than none, unless the user explicitly says otherwise.
4. Pull and copy. Completion: skill content on disk in the project.
   - Remote: `curl -L https://codeload.github.com/<repo>/tar.gz/<sha>`, then extract only the skill path with `tar -xzf` using the `<repo>-<sha>/<path>` prefix and `--strip-components=1`, into `<project>/.agents/skills/<name>/`. Wrapper targets extract alongside. Verify the target contains `SKILL.md` (or the expected files for a pulled group dir).
   - Local: `cp -R ~/.agents/skills/<name>/ <project>/.agents/skills/<name>/`. A missing local dir is a stop-and-report (the owner's machine holds that content), never a silent skip.
5. Build the plan. Completion: per-file action list covering everything below, no writes yet.
   - `<project>/.agents/skills/<name>/` — per-dir action: create, update (recorded SHA differs from upstream HEAD, files differ, or local copy differs), or skip (identical).
   - `<project>/AGENTS.md` — create or managed-insert per step 8.
   - `<project>/.agents/SKILL_DIRECTORY.md` — project index, fully owned by this skill: header plus one 4-field row per materialized skill (`<origin>, <skill>, <short description>, .agents/skills/<name>`).
   - `<project>/.agents/SKILL_SOURCES.md` — provenance, fully owned by this skill: one block per skill with origin, repo, path, branch, commit SHA, pull date (UTC), or "local copy from ~/.agents/skills/<name>".
   - `<project>/CONTEXT.md`, `<project>/HANDOFF.md` — template stubs, only when picked skills include doc-family members (descriptions mention context, handoff, or learnings). Create only if missing; never modify existing ones.
   - Deletions: dirs under `<project>/.agents/skills/` from a previous run but absent from the current list (mark by comparing against the existing project index rows). Report each; delete only on confirmation.
6. Confirm. Completion: explicit user go.
   - Print the plan grouped as CREATE / UPDATE / SKIP / DELETE with full project-relative paths, and each remote skill's resolved branch+SHA. Wait. No go, no writes.
7. Execute the copy set. Completion: all plan items done, deletions included.
8. Generate AGENTS.md. Completion: file exists with an intact managed section.
   - Missing file → create (template below). Existing file → insert or update only between `<!-- project-skills:managed -->` and `<!-- /project-skills:managed -->` fences; no fences present → append the fenced block at the end. Never reorder, reword, or delete anything outside the fences. Two managed sections in one file: merge into one block and report the repair.

   ```markdown
   <!-- project-skills:managed -->
   ## Agent Skills

   Copied to `.agents/skills/` (project index: `.agents/SKILL_DIRECTORY.md`, provenance: `.agents/SKILL_SOURCES.md`). Use these before improvising.

   | Skill | Path | Use it when | Entry conditions | Produces | Notes |
   |---|---|---|---|---|---|

   ## Composition rules

   <Chain steps with preconditions as `a → b` lines; "run first" preconditions; "save for when worth it" heavyweight tags. Derived from the picker flow view; overrides win.>

   ## Session rituals

   - Session start: <from overrides or picker flow view; omit when nothing applies.>
   - Session end: <from overrides; omit when nothing applies.>

   ## Context docs

   <If stubs created: keep CONTEXT.md (vocabulary/decisions) and HANDOFF.md (session continuity) current. Else: omit section.>
   <!-- /project-skills:managed -->
   ```

   - Table fill rules per row:
     - **Use it when**: trigger phrases and contexts, auto-extracted from the skill's own description (the "Use ... when ..." clauses), shortened to one clause; an override replaces the extracted text verbatim.
     - **Entry conditions**: what must be true before the skill makes sense; auto-extract only when the description or picker flow view states preconditions, otherwise `—`. Override wins.
     - **Produces**: the artifact or end state; auto-extract only when the description states an output, otherwise `—`. Override wins.
     - **Notes**: disambiguation and provenance only. Empty by default. A cleanup "Keep both" decision writes its disambiguation line here. Never leave Notes holding what belongs in Use-it-when.
   - When an auto-extracted field would just restate another column of the same row, write `—`. Never invent entry conditions or outputs the skill's own text does not claim.
9. Write the project index and provenance (step 5). Completion: all plan items done.
10. Verify. Completion: counts match the plan.
    - Copied skill count equals plan CREATE+UPDATE+SKIP total; every copied dir has its `SKILL.md`; AGENTS.md fences balanced (`grep -c "project-skills:managed"` returns exactly 2); project index rows equal copied skills.
    - Every AGENTS.md table row has non-empty `Use it when`.
    - Project index uses project-relative locators only (`.agents/skills/<name>`); provenance carries the remote URLs and SHAs.
11. Cleanup (inline redundancy pass). Completion: findings produced, decisions prompted, executed, owned artifacts resynced.
    - Inventory every skill under `<project>/.agents/skills/`. Score pairwise similarity: significant-word Jaccard over name + description, threshold 70 flags a pair. Produce findings: DUP SUSPECT pairs with both edge lines (name, description) and a removal or merge suggestion.
    - Degraded inputs (fewer than two skills): skip, note "cleanup skipped: <reason>" in the report, prompt nothing.
    - Deliver the step-10 verification and the cleanup findings as one combined report. Prompt once per flagged pair showing both edge lines and the suggestion. Choices: Remove / Merge / Keep both. Keep both ends that pair for this run and requires a one-line disambiguation written into both rows' Notes cells; if the user cannot distinguish the pair, re-offer Remove/Merge.
    - Execute confirmed decisions on project-local copies only:
      - Remove: delete `<project>/.agents/skills/<name>/`, list dangling references, drop its index row, AGENTS.md row, and workflow mentions.
      - Merge: assemble the merged `SKILL.md` per the suggestion into `<project>/.agents/skills/<proposed-name>/`, delete both source dirs, set `author:` to the local user (`whoami`), add a `merged-from: [<skill-A>, <skill-B>]` frontmatter line plus a one-line provenance header, and write "merged, locally owned" in its index row and AGENTS.md Notes cell. Never inherit source `author:` values. Check the proposed name against the project index first; collision means stop and pick a new name.
    - Resync every owned artifact after decisions: regenerate the project index, rebuild the AGENTS.md managed section, prune orphaned wrapper targets no longer referenced, re-run the step-10 counts.
    - Never touch the home index or `~/.agents` during cleanup; home changes are `skill-directory-sync` decisions.
12. Report. Completion: one combined report delivered — files by action, skills now usable in the project, how agents discover them (AGENTS.md → project index → skill dirs), cleanup findings or "no redundancies", decisions executed, and that re-running this skill is safe (sync, not duplicate).

## Re-run rules (idempotent sync)

- Identical content: skip silently, list under SKIP. For remote skills, "identical" means the recorded SHA in `.agents/SKILL_SOURCES.md` still equals upstream HEAD.
- Changed sources: overwrite, list under UPDATE.
- Dropped skills: delete their copied dirs, list under DELETE, only after explicit confirmation.
- User files outside `.agents/` and outside the managed fences: never touched.
- Keep-both disambiguation lines persist across re-runs; they drop only when one side of the pair leaves the set.
- Cleanup re-runs every time; prior keep-both decisions do not persist between runs, but the recorded disambiguation line is shown back to speed the decision.

## Pitfalls

- Pull closure is the classic miss: a wrapper skill's `SKILL.md` that references files outside its dir fails on first use if the targets were not pulled. Grep the links, walk them.
- Version resolution must happen before any write; a plan with unresolved SHAs is not a plan.
- Extracting a whole repo tarball into the project when only one skill dir was asked for: extract by path prefix, never the tarball root.
- Bare-repo locators are single-file skills: fetch the root `SKILL.md` only.
- Missing local skill content is a stop condition, not a skip; say which machine holds the content.
- AGENTS.md two-fence double run: detect and merge into one block, report the repair.
- The plan gate applies to every run, including re-runs with deletions. Deletions without explicit listing are forbidden.
- Invented table content is the quiet failure mode: `—` beats a plausible-sounding entry condition or output the skill never claims.
- Keep-both without disambiguation recreates the original ambiguity: no line, no Keep both.

## Verification

- `ls <project>/.agents/skills/<each materialized skill>/SKILL.md` succeeds for every listed skill.
- Every remote row in `.agents/SKILL_SOURCES.md` has a SHA and pull date; the SHA matches what was extracted.
- `grep -c "project-skills:managed" <project>/AGENTS.md` returns exactly 2.
- Project index row count equals materialized skill count; all locators are project-relative.
- Every AGENTS.md table row has non-empty `Use it when`; no Notes cell merely restates its row's Use-it-when cell.
- Re-running the procedure immediately after a run yields an empty CREATE/UPDATE/DELETE plan.
- The combined report contains the cleanup outcome: findings with decisions executed and resync summary, an explicit "no redundancies" line, or "cleanup skipped: <reason>".
