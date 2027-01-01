# ADR-003 - Predictable cost & lane-based model escalation

**Status**: accepted

**Context**: Using a flagship reasoning model for every routine edit, check, or log scan burns quota and money rapidly without improving routine output quality.

**Decision**:
1. Map every task to a `--task-class` and resolve the model from `opencode/models/<lane>.json`.
2. Use fast, high-throughput models for the orchestrator loop (`deepseek-v4.1-flash`) and routine builds/audits/decisions (`muse-ember-1.1`), reserving flagship models (`minimax-m4`) for the `architect` and `planning` lanes only when a concrete build blocker is named via `--architect-reason/--flagship-reason` (and any resolved `gemini-4-argon` always needs the same reason).
3. Configure a manual fallback chain (`<lane>-fallback.json`) and park tickets (`queue-on-exhaustion`) rather than auto-retrying or spilling into unauthorized pay-as-you-go endpoints.

**Consequences**: Lane/model parity is checked by `scripts/check-model-routing.sh`; executor spawn config lives in `scripts/sabo.py` (lane models in `sabo.toml` `[lanes]`). (The zero-token audit script `scripts/audit-lane-dispatch.sh` was removed in v1 step 8c.)
