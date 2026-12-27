# Workspace & Starter Skills Directory

Lite index: bundled workspace skills plus common remote open-source engineering skills. `project-skill-picker` and `project-agent-skills-onboard` read `~/.agents/SKILL_DIRECTORY.md` when present, else fall back to this file (`.agents/SKILL_DIRECTORY.md`).

Format: markdown table with columns Origin, Skill, Description, Locator — one row per skill.

| Origin | Skill | Description | Locator |
| --- | --- | --- | --- |
| local | workspace-setup | Interactive user-agent setup wizard for Super Agent Workspace | .agents/skills/workspace-setup |
| local | task-intake | Deduplicate incoming triggers classify autonomy strength open one ticket and assemble the brief | .agents/skills/task-intake |
| local | executor-dispatch | Enqueue ticket attach branch in main dir write mandate brief launch executor and enforce review | .agents/skills/executor-dispatch |
| local | check-catalog-review | Review CHECKS.md evidence costs and cadences and propose catalog changes as PRs | .agents/skills/check-catalog-review |
| local | continuous-improvement | Gather session evidence find friction and open one brain-updates PR | .agents/skills/continuous-improvement |
| https://github.com/mattpocock/skills | grilling | Grill the user relentlessly about a plan decision or idea in design-tree frontier rounds | .agents/skills/grilling |
| https://github.com/mattpocock/skills | grill-me | Alias skill that invokes grilling to sharpen a plan or design | .agents/skills/grill-me |
| https://github.com/DietrichGebert/ponytail | ponytail | Lazy senior dev mode smallest change that fully solves the task with lite full ultra levels | .agents/skills/ponytail |
| https://github.com/DietrichGebert/ponytail | ponytail-review | Quality review of a change for logic safety load tests speed and needed lines | .agents/skills/ponytail-review |
| https://github.com/JuliusBrussee/caveman | caveman | Terse caveman voice answer first fluff gone every technical fact kept | .agents/skills/caveman |
| local | project-skill-picker | Pick skills for a child repository from the skill index grouped as a flow | .agents/skills/project-skill-picker |
| local | project-agent-skills-onboard | Materialize chosen skills into a target repository and generate managed AGENTS.md section | .agents/skills/project-agent-skills-onboard |
| local | project-lifecycle | Website fork stage gates fork init role rules preview evidence and versioning | .agents/skills/project-lifecycle |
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
| https://github.com/anthropics/skills | frontend-design | Distinctive intentional visual design direction typography and non-templated UI aesthetics | .agents/skills/frontend-design |
| https://github.com/anthropics/skills | webapp-testing | Playwright end-to-end testing for critical journeys forms language switching and SEO assertions | .agents/skills/webapp-testing |
| https://github.com/garrytan/gstack | qa-only | Report-only QA that documents reproducible bugs with evidence and never edits code or tests | .agents/skills/qa-only |
| https://github.com/alirezarezvani/claude-skills | i18n-localization | Check translation sync plurals placeholders hardcoded strings and pseudo locales | .agents/skills/i18n-localization |
| local | ideas-intake | Index IDEAS/raw files into IDEAS/INDEX.md and suggest ranked next steps | .agents/skills/ideas-intake |
