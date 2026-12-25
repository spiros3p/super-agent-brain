# IDEAS index

Brief index over `IDEAS/raw/` — entries derive only from IDEAS files.
Mechanics: `.agents/skills/ideas-intake/SKILL.md` (hash-checked reads,
Files registry + deduplicated Tasks). Open the raw file behind a row
only when detail or implementation is requested. Statuses verified
against `main` at index time; merged ≠ done.

## Files

| File | SHA-256 | Indexed | Summary |
|---|---|---|---|
| `IDEAS/raw/2026-12-22-glm53flash-super-agent-brain_audit.md` | `701654e7e179` | `2026-12-25` | GLM external audit (30 findings) + improvement roadmap (M1 quota ladder, §6–7 features, C1–C10 consolidated takes) at commit `1638782` |
| `IDEAS/raw/2026-12-24-dh-super-agent-brain-productization.md` | `a279c32df5ff` | `2026-12-25` | Productization plan: positioning/ICP/non-goals, MVP commands (init/doctor/demo), license + open-core tiers/pricing, engineering roadmap P0 (CI/doctor/non-interactive setup); copy truncates mid-§4.3 |

## Tasks

| ID | Type | Task | Status | Source(s) | Next action | Notes |
|---|---|---|---|---|---|---|
| `IDEA-001` | epic | Wire quota ladder into dispatch path (M1 + §7.1) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §M1, §6.1, §7.1` | Ship children IDEA-002 + IDEA-003 + IDEA-004 | Snapshot design settled in audit round: cached snapshot, stale-fail-closed flagship, warn cheap lanes, quota-switch.tsv evidence |
| `IDEA-002` | ticket | Add quota snapshot writer (`quota-meter.sh --snapshot`, atomic tmp+mv) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.1` | Child of IDEA-001; writer runs from cron/U8 pre-step, never inline in guard | Guard must never call the HTTP meter (network in preflight) |
| `IDEA-003` | task | Enforce quota snapshot in `dispatch-guard.sh` (80% fallback-lane refusal, 95% nvidia-only/queue, stale fail-closed flagship) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §M1, §6.1` | Child of IDEA-001; append switch rows to `quota-switch.tsv` on refusal only | Exit 4 (meter error): fail closed flagship, warn cheap |
| `IDEA-004` | ticket | Park (not block) queued tickets on quota-flip guard re-runs in `queue-pump.sh` | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.1` | Child of IDEA-001; requeue/park instead of `blocked` | Guard re-run during drain must not strand work on a quota flip |
| `IDEA-005` | task | Provenance rows (5 skills) + productivity-LICENSE cleanup + ADR-012 lineage (M6/M7/C9) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §M6, §M7, §C9` | Verify upstream URL/commit/license per skill, then one PR; ADR-012 cites dsh-superagent lineage | License provenance is the one hygiene item with legal weight (audit §6.1) |
| `IDEA-006` | task | Extract routing-lib (lane allowlist + provider case); conf-lib already landed | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §6.2` | Extract lane/task-class/provider allowlists per `queue-lib.sh` precedent | conf part done 2026-12-24: `IDEA-024` |
| `IDEA-007` | ticket | Add state-dir self-audit check U14 (orphan locks, stale queue rows, unknown dispatch lanes) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §6.2` | Zero-token weekly awk check in CHECKS.md | State dir is load-bearing governance evidence |
| `IDEA-008` | ticket | Add queue depth + oldest-ticket age facts to digest | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §6.2` | Append per-repo depth/age lines in `digest.sh` prompt facts | Zero-token; surfaces starvation before surprise |
| `IDEA-009` | epic | Remote runner as second seat class (designer/tester/review remote) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.2` | Owner decision first: conflicts with current review-stays-local hard rule | Decide-item: done = owner decision recorded in `REVIEW.md`/`ROUTING.md` |
| `IDEA-010` | task | Structured digest artifact (zero-token facts block, model only when interpretation needed) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.3` | Render TICKETS + queue + quota + check evidence deterministically | `digest.test.sh` stub seam already exists |
| `IDEA-011` | ticket | ADR status header (machine-readable) + checker | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.4` | Add status/date/supersedes line per ADR + awk checker beside `check-adr-refs` | Deprecated checkers exist; status drift currently manual |
| `IDEA-012` | ticket | Skills drift check U15 (manifest hashes vs skill files/licenses) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.5` | Hash manifest in CHECKS.md row + zero-token check | Would have caught orphaned `productivity-LICENSE` (M7) |
| `IDEA-013` | task | Split 1391-line `remote-opencode-exec.sh` at seams; remove/wire dead handlers | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C2` | Extract session/poll/permission/handoff library; fixtures stay the contract | Verify `reply_*` reachability before carrying into split |
| `IDEA-014` | task | Generate model configs from ROUTING.md + drift check (C3) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C3` | New `generate-model-configs.sh`; checker fails on drift | Kills ~22-file parallel maintenance |
| `IDEA-015` | task | Python parity: pyproject + ruff + pytest on ticket_lib/reminder math (C4) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C4` | Add config + suites; wire into CI | `py_compile` gate already landed |
| `IDEA-016` | ticket | Generated suite list in scripts/README + Mermaid loop diagram (C5) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C5` | Generator reads `run-tests.sh` suites array; one Mermaid block in README | Manual rows updated in PR #22/#29; generator still open |
| `IDEA-017` | task | CHANGELOG v0.1.0 + tag + CONTRIBUTING + SECURITY (C6) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C6` | Keep-a-Changelog from v0.1.0; SECURITY points at secret-scan policy | Repo demands CHANGELOG of forks at release time, keeps none yet |
| `IDEA-018` | task | `doctor.sh` + scripted SETUP defaults + bootstrap upgrade (C7) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C7; raw/2026-12-24-dh-super-agent-brain-productization.md §2.1, §4.2, §4.3` | Operator preflight table; `--network` probe opt-in; bootstrap prints next prompt | Anchor pattern exists in `executor-preflight.sh` |
| `IDEA-019` | task | Demo platform + hostile fixtures + ROUTING verification column (C8) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C8; raw/2026-12-24-dh-super-agent-brain-productization.md §2.1 (demo)` | `examples/demo-platform/` two-repo quickstart test; corrupt/truncated fixtures; per-slug verified status | Sequence after IDEA-018 doctor |
| `IDEA-020` | ticket | Scheduled risk-log producer (C10) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C10` | Zero-token scheduled run appends dated RISK-LOG row | Manual rows exist since PR #29; producer still open |
| `IDEA-021` | ticket | Strict-mode completion for remaining entry scripts (C1 residual) | open | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C1` | `set -euo pipefail` on remaining `set -eu` entry scripts, identity five first | Shellcheck gate itself done (`IDEA-026`) |
| `IDEA-022` | task | Fork fleet telemetry table for weekly digest (§7.6) | parked | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.6` | Trigger: first fork scaffolded | Reads template SHA stamps vs template HEAD |
| `IDEA-023` | ticket | FREDDO.md/CASE_STUDY adoption track doc (§7.7) | parked | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §7.7` | Trigger: adoption track starts | Facts citable from audit + public history only |
| `IDEA-024` | task | Extract conf-lib for workspace.conf parsing | done | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §6.2` | — | done 2026-12-24: PR #29, `scripts/conf-lib.sh` (6 callers) |
| `IDEA-025` | task | Mechanical hardening set M2–M5 + quota/pr-notify tests | done | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §M2, §M3, §M4, §M5, §6.1` | — | done 2026-12-24: PR #22/#28, suites `quota-meter.test.sh` + `pr-notify.test.sh` |
| `IDEA-026` | ticket | Shellcheck CI gate at warning level (C1 gate part) | done | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §C1`; `raw/2026-12-24-dh-super-agent-brain-productization.md §4.1` | — | done 2026-12-24: PR #29, `-S warning` clean |
| `IDEA-027` | ticket | Offline digest test with stub dsh | done | `raw/2026-12-22-glm53flash-super-agent-brain_audit.md §6.1` | — | done 2026-12-24: PR #29, `scripts/digest.test.sh` (registered suite in `run-tests.sh`) |
| `IDEA-028` | ticket | Decide Community license strategy (Apache-2.0/clean MIT vs keep MITNC-1.0) | open | `raw/2026-12-24-dh-super-agent-brain-productization.md §3.1, §3.2` | Owner decision recorded here with rationale | Decide-item: dh plan recommends Apache-2.0 or clean MIT for Community, commercial restrictions only in hosted/enterprise layers. Conflicts with owner MITNC-1.0 decision 2026-12-24 (super-agent-brain PR #30) — needs explicit owner re-decision, not silent adoption |
| `IDEA-029` | task | Define open-core packaging tiers + active-agent pricing | open | `raw/2026-12-24-dh-super-agent-brain-productization.md §3.3, §3.4, §3.5` | Draft tier one-pager (Community free / Team Cloud $49 / Enterprise $199 per active agent-month) | Blocked on IDEA-028 license decision; pricing is dh proposal, not owner-approved |
