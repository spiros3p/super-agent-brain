# Workspace & Starter Skills Directory

Lite index: bundled workspace skills plus common remote open-source engineering skills. `project-skill-picker` and `project-agent-skills-onboard` read `~/.agents/SKILL_DIRECTORY.md` when present, else fall back to this file (`.agents/SKILL_DIRECTORY.md`).

Format: markdown table with columns Origin, Skill, Description, Locator — one row per skill.

| Origin | Skill | Description | Locator |
| --- | --- | --- | --- |
| local | workspace-setup | Use for setting up this workspace for a platform for the first time, adding/removing platform repositories, or reconfiguring harnesses and models | .agents/skills/workspace-setup |
| local | task-intake | Use when any trigger arrives (human request, enabled check, CI event, or in-flight follow-up) | .agents/skills/task-intake |
| local | executor-dispatch | Use when an accepted brief is ready for work | .agents/skills/executor-dispatch |
| local | continuous-improvement | Use at the end of a work session, weekly, or on demand | .agents/skills/continuous-improvement |
| local | ideas-intake | Invoke when files appear or change under IDEAS/raw/, when the owner wants IDEAS indexed, refreshed, or otherwise brought up to date, or when they ask what to work on next — backlog picks, roadmap items, next-step suggestions | .agents/skills/ideas-intake |
| https://github.com/mattpocock/skills | grilling | Grill the user relentlessly about a plan, decision, or idea | .agents/skills/grilling |
| https://github.com/mattpocock/skills | grill-me | A relentless interview to sharpen a plan or design | .agents/skills/grill-me |
| https://github.com/DietrichGebert/ponytail | ponytail | Lazy senior dev mode: the smallest change that fully solves the task, and a reply a busy human understands in one read | .agents/skills/ponytail |
| https://github.com/DietrichGebert/ponytail | ponytail-review | Quality review of a change: is the logic right, is it safe, does it hold under real load, is risky code tested, is it fast enough, and is every line needed | .agents/skills/ponytail-review |
| https://github.com/JuliusBrussee/caveman | caveman | Terse caveman voice: answer first, fluff gone, every technical fact kept | .agents/skills/caveman |
| local | project-skill-picker | Pick skills for a new project from the home lite index descriptions, grouped as a flow | .agents/skills/project-skill-picker |
| local | project-agent-skills-onboard | Materialize chosen skills into a target project: pull remote skills from their index locators at latest default-branch HEAD and copy locally-owned skills into the project .agents root, generate AGENTS.md with a managed skills section, write the project SKILL_DIRECTORY.md and .agents/SKILL_SOURCES.md provenance, scaffold CONTEXT/HANDOFF stubs, then run an inline redundancy cleanup pass | .agents/skills/project-agent-skills-onboard |
| local | project-lifecycle | Use for website forks | .agents/skills/project-lifecycle |
| https://github.com/addyosmani/agent-skills | api-and-interface-design | Design stable APIs and module interfaces before implementation | https://github.com/addyosmani/agent-skills/tree/main/skills/api-and-interface-design |
| https://github.com/addyosmani/agent-skills | frontend-ui-engineering | Build accessible responsive frontend interfaces with solid component boundaries | https://github.com/addyosmani/agent-skills/tree/main/skills/frontend-ui-engineering |
| https://github.com/addyosmani/agent-skills | browser-testing-with-devtools | Drive Chrome DevTools to test and debug web apps | https://github.com/addyosmani/agent-skills/tree/main/skills/browser-testing-with-devtools |
| https://github.com/JuliusBrussee/caveman | investigate-first | Diagnose ambiguous failures before editing using evidence-ranked hypotheses | https://github.com/JuliusBrussee/caveman/tree/main/skills/investigate-first |
| https://github.com/JuliusBrussee/caveman | surgical-patch | Fix bugs and small behavior changes at the narrowest responsible layer | https://github.com/JuliusBrussee/caveman/tree/main/skills/surgical-patch |
| https://github.com/JuliusBrussee/caveman | lean-build | Build feature work with strict scope and explicit stop conditions | https://github.com/JuliusBrussee/caveman/tree/main/skills/lean-build |
| https://github.com/JuliusBrussee/caveman | safe-refactor | Restructure code while preserving behavior with verification around structural edits | https://github.com/JuliusBrussee/caveman/tree/main/skills/safe-refactor |
| https://github.com/JuliusBrussee/caveman | migration | Implement reversible compatibility-safe schema data API and dependency migrations | https://github.com/JuliusBrussee/caveman/tree/main/skills/migration |
| https://github.com/JuliusBrussee/caveman | verify-and-stop | Prove existing work meets acceptance conditions without expanding scope | https://github.com/JuliusBrussee/caveman/tree/main/skills/verify-and-stop |
| https://github.com/mattpocock/skills | implement | Implement a piece of work based on a spec or set of tickets | https://github.com/mattpocock/skills/tree/main/skills/engineering/implement |
| https://github.com/mattpocock/skills | tdd | Test-driven development red green refactor workflow | https://github.com/mattpocock/skills/tree/main/skills/engineering/tdd |
| https://github.com/anthropics/skills | frontend-design | Guidance for distinctive, intentional visual design when building new UI or reshaping an existing one | .agents/skills/frontend-design |
| https://github.com/anthropics/skills | webapp-testing | Playwright end-to-end testing for site forks | .agents/skills/webapp-testing |
| https://github.com/garrytan/gstack | qa-only | Report-only QA | .agents/skills/qa-only |
| https://github.com/alirezarezvani/claude-skills | i18n-localization | Use when adding UI text, adding or shipping a language, reviewing translation files, or building i18n into an app | .agents/skills/i18n-localization |
