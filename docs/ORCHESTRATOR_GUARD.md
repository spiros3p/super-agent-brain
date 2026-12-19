# ORCHESTRATOR_GUARD.md - 3-step loop that enforces the orchestrator boundary

Hard gates, not prose, prevent the orchestrator from drifting into direct task implementation or concurrent local executor runs. Honest scope: the governor is a **pre-check** — it cannot see the actual command. `dispatch-guard.sh` (dispatch), `pr-merge.sh` (merge), and `release-guard.sh` (transport) are the enforcement points.

## The loop: classify, dispatch, ledger

1. **Classify** every intended direct action first:
   `scripts/orchestrator-governor.sh --action <read-only|merge|transport|task|owner-only|free-text> [--ticket <short>] [--class <task-class>] [--lane <lane>] [--job-id <id>]`.
   - Exit `0` (`read-only`, `merge`, `transport`) means act directly.
   - Exit `64` (`task`, `owner-only`, or any free-text description) means stop; output prints the exact executor command template.
   - Evidence-bound: `merge` ALLOW requires a build/build-fallback row for `--ticket` in `.opencode-exec/dispatch-log.tsv`; `transport` additionally requires a `release-<slug>-vX.Y.Z` ticket. Missing evidence denies (exit 64). `read-only` needs no evidence. `OPENCODE_EXEC_STATE` is honoured as the log location only under `GOVERNOR_ALLOW_TESTS=1` (tests); in production the governor always reads the platform log, so a forged state dir cannot mint evidence.
2. **Dispatch** denied task work — never do it directly:
   - Run `scripts/dispatch-guard.sh` preflight.
   - Launch `scripts/opencode-exec.sh` (local) or `scripts/remote-opencode-exec.sh` (if remote runner is configured and healthy).
3. **Ledger + lock** every local launch:
   - `scripts/orchestrator-jobs.sh record --job-id <id> --ticket <short> --lane <lane>`.
   - Max 1 local executor globally; `record` refuses a second local run (exit 64), and `opencode-exec.sh` holds an exclusive OS `flock` on `.opencode-exec/local.lock`.
   - Check `scripts/orchestrator-jobs.sh list` instead of busy-polling.
   - When finished or killed, `scripts/orchestrator-jobs.sh clear --job-id <id>` frees the slot.
