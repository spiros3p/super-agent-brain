# ADR-003 - Predictable cost & lane-based model escalation

**Status**: accepted

**Context**: Using a flagship reasoning model for every routine edit, check, or log scan burns quota and money rapidly without improving routine output quality.

**Decision**:
1. Map every task to a `--task-class` and resolve the model from `opencode/models/<lane>.json`.
2. Use fast, high-throughput models for the orchestrator loop (`deepseek-v4.1-flash`) and routine builds/audits/decisions (`muse-spark-1.3-contributor`), reserving flagship models (`gemini-4-argon`) for the `architect` and `planning` lanes only when a concrete build blocker is named via `--flagship-reason`.
3. Configure deterministic fallback chains (`<lane>-fallback.json`, `<lane>-fallback-2.json`) and park tickets (`queue-on-exhaustion`) rather than spilling into unauthorized pay-as-you-go endpoints.

**Consequences**: Enforced by `scripts/dispatch-guard.sh`, `scripts/opencode-exec.sh`, and audited zero-token by `scripts/audit-lane-dispatch.sh`.
