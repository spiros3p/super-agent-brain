# ADR-002 - Hybrid harness: orchestrator seat + isolated executor seat

**Status**: accepted

**Context**: Running orchestration, planning, code edits, and code reviews inside a single long-lived agent context causes context bloat, self-review bias, and accidental direct edits across multiple repositories.

**Decision**: Split responsibilities across two distinct seats:
1. **Orchestrator seat** (default: `dsh`): holds the long-lived conversation with the human, maintains the brain markdown, triages requests, writes briefs, runs preflight guards, and merges qualifying `dev` PRs. It never writes product code.
2. **Executor seat** (default: `opencode` via `scripts/sabo.py` spawn config): runs isolated per-ticket sessions in a child repository's main checkout on branch `opencode/<ticket>`. Build lanes use the `build` agent; review, audit, planning, and decision lanes use the read-only `plan` agent (edit and bash denied).

**Consequences**: The orchestrator context stays lean and focused on coordination while executors get clean, scoped context packs per ticket.
