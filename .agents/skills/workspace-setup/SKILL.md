---
name: workspace-setup
description: >
  Use for setting up this workspace for a platform for the first time, adding/removing
  platform repositories, or reconfiguring harnesses and models.
---

# Skill: workspace-setup

**Name**: workspace-setup
**Use when**: setting up this workspace for a first time, adding/removing platform repositories, or reconfiguring harnesses and models.

Core principles:

1. **Facts from disk first**: inspect moved git repos (`git remote -v`, branches, `package.json` / `pyproject.toml` / `Cargo.toml` / `Dockerfile` / `.github/workflows/`) before asking the human; never ask for a fact readable from a repo.
2. **One phase at a time** (or `.agents/skills/grilling/SKILL.md` when design branches): present defaults so the user can reply `yes`.
3. **Our setup is the default**: propose **dsh** orchestrator + **opencode** executor + the `ROUTING.md` routing table unless customized.

Follow `SETUP.md` Phases 1-5 (single home) end-to-end. Then hand off to `FIRST_BOOT.md` preflight (smoke-lane check on clean tree, one supervised task).
