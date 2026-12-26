# ORCHESTRATOR_GUARD.md - 3-step loop that enforces the orchestrator boundary

Hard gates, not prose, prevent orchestrator drift into direct task implementation or concurrent local executor runs. Honest scope: governor is **pre-check** — cannot see actual command. `dispatch-guard.sh` (dispatch), `pr-merge.sh` (merge), `release-guard.sh` (transport) = enforcement points.

## The loop: classify, dispatch, ledger

1. **Classify** every intended direct action first:
   `scripts/orchestrator-governor.sh --action <read-only|merge|transport|task|owner-only|free-text> [--ticket <short>] [--class <task-class>] [--lane <lane>] [--job-id <id>]`.
   - Exit `0` (`read-only`, `merge`, `transport`) = act directly.
   - Exit `64` (`task`, `owner-only`, any free-text description) = stop; output prints exact executor command template.
   - Evidence-bound: `merge` ALLOW requires build/build-fallback row for `--ticket` in `.opencode-exec/dispatch-log.tsv`; `transport` additionally requires `release-<slug>-vX.Y.Z` ticket. Missing evidence = deny (exit 64). `read-only` needs no evidence. `OPENCODE_EXEC_STATE` accepted as log location only under `GOVERNOR_ALLOW_TESTS=1` (tests); production: governor always reads platform log, forged state dir cannot mint evidence.
2. **Dispatch** denied task work — never do it directly:
   - Run `scripts/dispatch-guard.sh` preflight.
   - Launch `scripts/opencode-exec.sh` (local) or `scripts/remote-opencode-exec.sh` (if remote runner configured and healthy).
3. **Ledger + lock** every local launch:
   - `scripts/orchestrator-jobs.sh record --job-id <id> --ticket <short> --lane <lane>`.
   - Max 1 local executor globally; `record` refuses second local run (exit 64); `opencode-exec.sh` holds exclusive OS `flock` on `.opencode-exec/local.lock`.
   - Check `scripts/orchestrator-jobs.sh list` instead of busy-polling.
   - When finished or killed, `scripts/orchestrator-jobs.sh clear --job-id <id>` frees slot.
