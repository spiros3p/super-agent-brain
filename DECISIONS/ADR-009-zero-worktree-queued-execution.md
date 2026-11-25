# ADR-009 - Zero worktrees, queued per-repo execution in main checkouts

**Status**: accepted

**Context**: Persistent `git worktree` directories drift over time (dirty trees, stale base branches, duplicate node_modules consuming disk and RAM), and concurrent local executors can exhaust memory on small VPS instances.

**Decision**:
1. **Zero worktrees**: executors run directly in the child repository's main checkout (or the workspace root for brain tickets) on branch `opencode/<ticket>`, validated by `scripts/main-dir.sh`.
2. **Fail-closed base sync**: before every run, `scripts/opencode-exec.sh` fetches `origin`, requires a clean working tree, verifies `origin/<base>`, and safe-attaches `opencode/<ticket>` (never `-B`).
3. **Queued serial execution**: locally, max 1 executor runs globally (`.opencode-exec/local.lock`) and max 1 active task per repo. Additional tickets queue in `scripts/repo-queue.sh` (reviews sorted first) and drain via `scripts/queue-pump.sh`.

**Consequences**: Predictable memory footprint, zero worktree drift, and deterministic per-repo queuing.
