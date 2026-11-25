# ADR-001 - Brain in markdown, swappable harness seats

**Status**: accepted

**Context**: Coding agent harnesses and LLM leaders change every few months. Tying platform memory, rules, and workflows to a single proprietary agent tool causes total context loss whenever tools swap.

**Decision**: The platform knowledge base ("the brain") lives entirely in versioned markdown files and deterministic shell/Python scripts at the workspace root. Harnesses (such as `dsh` and `opencode`) are treated as swappable seats that read the brain.

**Consequences**: Harnesses and models can be swapped or upgraded in `ROUTING.md`, `dsh/models/`, and `opencode/models/` without losing operational memory, guardrails, or service context.
