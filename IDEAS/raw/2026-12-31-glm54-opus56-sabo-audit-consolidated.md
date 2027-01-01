# SABO v0.9.0 — Consolidated audit (two independent audits, reconciled)

**Target:** `spiros3p/super-agent-brain`, commit `56a9cbb`, tag `v0.9.0`. Both audits dated 2026-12-31.
**Goal both are judged against:** a personal tool that turns tasks into working software, Dockerized on a small always-on VPS. No productisation.

**Sources.** **A** = the audit delivered in this session (`sabo-audit.md`). **B** = the parallel Opus 5.6 audit (`2026-12-31-opus5.6-sabo-v1-audit.md`). Neither saw the other's results before finishing.

**Reconciliation rule.** Every finding that one audit has and the other lacks was re-checked by me against a fresh clone at `56a9cbb` before inclusion. Labels: **REPRODUCED** (I ran it and saw the wrong result), **VERIFIED** (I read the cited lines and the defect follows), **B-RAN** (B reproduced it; I confirmed the code path but could not run the real harness), **B-RAN-OC** (B ran it with real opencode 2.6.7 and a mock model server; I could not run opencode at all).

---

## 1. Consolidated verdict

The two audits agree on the present score to within 0.1 (A 3.8, B 3.7) and on the diagnosis: **the guards are strong, the delivery loop is weak, and SABO proves that a commit exists rather than that software works.** B found the most important consequence of that (F01: failing tests still end as `done`); A confirmed it in code and had missed it.

**Reconciled rating: 3.7/10 now; 6.5–7/10 after the plan in §6, and only if the gates in §6 pass.** A's earlier forecast of 7.8 assumed infrastructure changes would be enough; B's cap of 7 is right, because neither audit has live-model quality data and no infrastructure fix makes an orchestrator brief well or a reviewer judge well.

| Dimension | A now | B now | **Now** | **After plan (gated)** |
|---|---|---|---|---|
| Correctness & logic | 5.0 | 4.5 | 4.5 | 7.0 |
| Edge cases & error handling | 5.5 | 5.0 | 5.0 | 7.0 |
| Performance on a small VPS | 3.5 | 4.0 | 3.5 | 6.5 |
| Readability, maintainability & design | 3.0 | 3.0 | 3.0 | 6.5 |
| Simplicity of use | 3.0 | 2.0 | 2.5 | 7.0 |
| Fit for the stated goal | 2.5 | — | 2.5 | 7.0 |
| **Mean, five shared dimensions** | 3.8 | 3.7 | **3.7** | **6.8** |

Including the sixth row (goal fit, scored only by A), the present mean is 3.5 and the after mean stays 6.8.

A's "correctness" score was too generous: it did not account for F01–F04, which are correctness failures in the delivery path.

---

## 2. Where the audits agree (found independently — treat as certain)

| Theme | A | B |
|---|---|---|
| Pipeline never chains build → verify → review → fix → PR; every transition is a manual or LLM step | P2 | C4, PF3 |
| Pump cron every 2 hours; stage latency is hours | P2 | PF3, PF4 |
| No total executor cap; unbounded state growth (review sessions never deleted) | P1, P3 | PF2 |
| Persistent per-(repo × role) session accumulates old tickets | P4 (noted, unmeasured) | PF1 (measured) |
| Review verdict is a stdout marker; reviewer cannot see the diff itself | S6 weakness | C5 |
| Risk lint is keyword matching that is trivially evaded | E3 (false negatives) | E5 (false positives) |
| Approval protocol (GitHub comment with two hashes) does not fit one person | Phase 2 (delete) | E5 (delete) |
| Shared globals across `exec-*.sh`; the split is cosmetic | M1 | "Shared globals" |
| Comments cite audit tickets; prose references line numbers past end of file | M2, M4 | "History in code" |
| ~10 TSV ledgers for one task; joins in `awk` | (noted) | explicit |
| Product residue and productisation files should go | Phase 3 | strip list |
| Test suite fails on a clean host without sudo | E10 | "How findings were checked" |
| One command should own the loop; SQLite should hold state | Phase 2 | v1 shape |
| Do not add more guards, ledgers, ADRs or lanes before v1 | "what not to build" | "Do not add before v1" |

---

## 3. What one audit found and the other missed

### 3.1 Found by B, not A — my verification

| B ID | Finding | My verification |
|---|---|---|
| C1 | **Broken code counts as done.** `VERIFY_CMD_*` runs only in the opt-in pre-spawn preflight. The post-run critic checks commit evidence, non-empty patch and clean tree — never the repo's tests. | **VERIFIED.** `executor-preflight.sh:82-91` is called only at `opencode-exec.sh:488-491` (pre-spawn, opt-in). `pump-finalize.sh:95-131` has no verify step. |
| C2 | **Unpushed work reported as success.** If the agent commits itself, the tree is clean, so the scripted scan and push are skipped and the run exits 0. If a push fails once, a rerun has a clean tree and never pushes. | **VERIFIED.** `exec-outcome.sh:308` runs the scripted commit only when `_pre_dirty` is non-empty; the exit-23 message says "tree clean post-commit, restore proceeds". |
| C3 | **A normal app scaffold is refused.** Junk-path segments include `build`, `dist`, `coverage`; secret-name prefixes `secrets*` and `credential*` match any basename; defaults of 50 new files and 5,000 diff lines reject a 6,500-line lockfile. | **VERIFIED.** `scripted-commit.sh:40-43` (segments and limits), `:124` (name prefixes). `src/app/build/page.tsx` matches the `build` segment; `src/lib/secrets.ts` matches `secrets*`. |
| E1 | **One refused commit locks the whole repo.** Refusals skip the stash by design, so the checkout stays dirty on the ticket branch and every other ticket in that repo exits 64. | **VERIFIED.** `exec-outcome.sh:442-446,467-468` ("NO stash made … checkout left dirty"); `opencode-exec.sh:518` ("refusing dirty tree"). |
| E2 | **Existing remote branch ignored.** With no local branch, the ticket branch is always cut from the base, never from `origin/opencode/<ticket>`. After a re-clone, earlier work is invisible and the later push is rejected. | **VERIFIED.** No reference to `origin/opencode/*` anywhere in `exec-sync.sh` or `opencode-exec.sh`; `exec-sync.sh:259` cuts from `refs/remotes/origin/$BASE`. |
| E3 | **Stuck detector traps healthy tickets.** The fourth build of a ticket is blocked after three successes, and a same-named ticket in another repo is blocked on its first run. | **VERIFIED.** `stuck-detect.sh:74-82` counts every dispatch row regardless of outcome; the caller at `pump-prepare.sh:106` greps `STUCK ticket=$ticket lane=$lane ` without `repo=`. |
| E5 | **Risk lint false positives.** `rm -rf ./dist` rates HIGH, which demands a GitHub comment with two hashes. | **REPRODUCED.** `rm -rf ./dist` → `risk: HIGH (patterns: rm_rf_root)`. |
| E6 | **`doctor` accepts opencode 1.x** (the npm `opencode-ai` package); the wrapper needs v2's `--standalone` and fails with 1.x. | **VERIFIED** by reading. `doctor.sh:402` only checks an unset pin; `exec-spawn.sh:380-382` hard-codes `--standalone`. B ran it. |
| E7 | **Merge refuses repos without CI** and refuses a default branch without a GitHub ruleset; SABO's own doctor says GitHub Free cannot enforce rulesets on private repos. | **VERIFIED.** `pr-merge.sh:325-347,402`; `doctor.sh:526`. |
| PF1 | **Every ticket drags old tickets along.** Final prompt grew 49 KB → 137 KB over six unrelated tickets; a two-line change held it at 49 KB and halved total bytes sent. | **B-RAN-OC.** Consistent with `exec-spawn.sh:216-217` (session id keyed by repo and role only). |
| PF2 Fail B | **Background processes started by the agent survive the run** (six tickets left six processes). | **VERIFIED** by reading: no post-run process sweep; `queue-supervisor.sh:38-50` group-kills only on TERM/INT. B observed it. |
| PF4 | **Pump waits for the slowest repo** before finishing the batch. | **VERIFIED** by reading (batch barrier, no refill). |
| PF5 | **A repo without a remote cannot run.** | **VERIFIED.** A observed the same behaviour and wrongly treated it as correct fail-closed. For local-only repos it is a blocker. |
| Strip wave 1 | 288 → 218 files; suite result unchanged. | **VERIFIED arithmetic:** exactly 70 files exist at the named paths; no other test sources a deleted script. |
| "About 98,000 words in repo" | Brain size. | **VERIFIED:** 98,785 words of tracked Markdown. The 12 core boot files alone are ~10,400 words (≈13–14k tokens); B's ~27k-token boot figure covers a wider set I could not reproduce exactly. |

Every B finding I checked held. None was dropped.

### 3.2 Found by A, not B

| A ID | Finding | Status under the consolidated plan |
|---|---|---|
| C1 | **Per-repo lock bypass through a symlinked path** (second executor launched while the lock was held). **REPRODUCED.** | Must be a requirement for the runner: one repo identity from `git rev-parse --git-common-dir`, resolved with `pwd -P`. |
| E1 | **Sandbox group-sharing makes `.git/hooks`, `.git/config` and `scripts/` writable by the sandbox user**, and owner-side git then runs there without disabling hooks. **VERIFIED.** | Moot under B's posture (strip `exec-user-setup.sh`; agent and wrapper share one uid inside the container). Still fix it if isolation is ever kept. |
| C4, C5, E4, E5 | Governor is self-classification and its evidence is a forgeable TSV row; approval head is bound before the fetch that moves it; phrase is an unanchored substring; replay ledger relocatable via env. **VERIFIED.** | Moot: B's wave 2 deletes the governor and `owner-confirm`. |
| E4 (env) | Ungated env seams: `PR_MERGE_BIN`, `DISPATCH_LOG`, `ROLE_SCOPE_ALLOW_TESTS` (disables the privilege drop), `OPENCODE_EXEC_STATE`. **VERIFIED.** | Mostly moot after strip waves 2–3. The runner must have no test seams on production paths. |
| C3 | Completed work is re-dispatched if the supervisor is killed before writing its marker. **VERIFIED.** | Solved by construction in the SQLite runner (compare-and-set on status, start journal). |
| C6 | `sabo init` regenerates `workspace.conf` from a stale hard-coded template and deletes 45 lines of docs. **REPRODUCED.** | Moot: `init.sh` is replaced in wave 3. Do not bother fixing it in Bash. |
| C7 | Three slug functions for one concept; `queue_slug` is lossy (`a/b` collides with `a__b`). **VERIFIED.** | Runner requirement (same as C1). |
| E6–E9, E11, E12 | Fail-open on a missing `conf-lib.sh`; `gh pr view --json files` 100-file cap; proxy forwards DELETE/PUT; secret lint misses `LLM_KEY=`; `gh-agent.sh` falls back to the owner's identity; temp-file leak; SIGPIPE at ≥64 KB of paths. **VERIFIED.** | Components deleted in waves 2–3, except: keep both secret scanners (B's "Keep" list) and add the `LLM_KEY`-style name rule to the scanner. |
| P5 | `plan_snapshot_digest` hashes every untracked file twice per plan run. **VERIFIED.** | Keep the integrity check; accept the cost. |
| ShellCheck | 0 errors across production scripts. | Carries over as a CI check for whatever Bash remains. |

### 3.3 Verified here for the first time (neither audit lists it)

| Finding | Evidence |
|---|---|
| **The quota check can stall the whole queue silently.** `quota-meter.sh:87` runs `curl` with no `--max-time` or `--connect-timeout`, and the pump refreshes a stale quota snapshot *after* taking its singleton lock (`queue-pump.sh:121`, refresh at `:132-166`). A hanging provider endpoint holds the lock indefinitely; every later cron pump exits 0 at the lock. The code comment says "fail-open … never aborts the pump", but a hang never fails. | **REPRODUCED:** with a stub `curl` that stalls 4 s, `quota-meter.sh --snapshot` ran 4 s with no cut-off. Order of lock and refresh **VERIFIED** by reading. |

---

## 4. Conflicts and how they are resolved

| # | Conflict | Resolution |
|---|---|---|
| 1 | A's queue reviewer called `stuck-detect.sh` "sound". B says it traps healthy tickets. | **B is right; A retracts.** The detector counts rows regardless of outcome, and its caller ignores `repo`. Consequence for sequencing: any repair loop (B's C1/C4) re-dispatches the same ticket+lane, so the detector must be removed or made outcome-aware *before* repair turns are added. |
| 2 | A found the risk lint evades (false negatives); B found it over-triggers (false positives). | Both are true and both were reproduced. The lint is wrong in both directions. Both audits recommend deleting it; A concedes the point. |
| 3 | **Isolation posture.** A: make the container the trust boundary and keep the key-injecting proxy (fix the hook door). B: strip the proxy and `exec-user-setup.sh`, accept that the agent can read model and GitHub keys inside the container. | **Owner decision (§7).** Recommended default for v1: B's posture, with the GitHub token scoped to the work repos and no production credentials in the container. Reason: isolation already ships off, the proxy's upstream URL is unverified per ADR-019, and a personal tool on one box gains little from a second uid. Revisit the proxy only if untrusted repos are ever run. |
| 4 | Sessions: A flagged unverified compaction; B measured growth and proposes per-ticket sessions, reversing ADR-015 Decision 3. | Adopt B's fix (per-ticket session and directory; repair turns keep context). A's P4 concern is the same finding without the measurement. |
| 5 | Rating after fixes: A 7.8, B 6.8. | **6.8, gated.** A's number assumed infrastructure alone closes the gap; it does not. The gate in §6 step 6 is what makes the forecast falsifiable. |
| 6 | A proposed SQLite in a "Phase 2"; B proposes a small Python runner with SQLite and refuses any port without green black-box tests. | Same design. Adopt B's rule: write the acceptance tests first, then the runner, then delete the Bash it replaces. |
| 7 | B keeps `quota-meter.sh`; A would delete it (the proxy counts usage). | Under B's posture the proxy is gone, so keep `quota-meter.sh` — after adding the curl timeout (§3.3). |
| 8 | A treated "repo without a remote" as correct fail-closed behaviour; B treats it as a blocker. | B is right for the goal: personal repos may be local-only. Allow them; report `local commit only`. |

---

## 5. Consolidated finding register

Severity is for the stated goal. "Plan" points at the step in §6 that resolves it.

### Blocks the goal

| ID | Sev | Finding | Source | Evidence | Plan |
|---|---|---|---|---|---|
| F01 | HIGH | Failing repo tests still end as `done`; no post-build verify exists. | B C1 | VERIFIED / B-RAN | 3 |
| F02 | HIGH | Work the agent committed itself is neither scanned nor pushed, yet the run exits 0; a failed push is never retried. | B C2 | VERIFIED / B-RAN | 2 |
| F03 | HIGH | A normal scaffold is refused: `build`/`dist`/`coverage` path segments, `secrets*`/`credential*` basenames, 50-file and 5,000-line limits. | B C3 | VERIFIED / B-RAN | 2 |
| F04 | HIGH | A refused commit leaves the checkout dirty and blocks every other ticket in that repo until a human cleans up. | B E1 | VERIFIED / B-RAN | 2 |
| F05 | HIGH | The risk lint is wrong in both directions: `rm -r --force /` and `find / -delete` rate LOW; `rm -rf ./dist` rates HIGH. | A E3 + B E5 | **REPRODUCED both ways** | 7 |
| F06 | HIGH | Quota `curl` has no timeout and runs under the pump's singleton lock: one hanging endpoint stalls the queue indefinitely and silently. | §3.3 | REPRODUCED / VERIFIED | 5 |
| F07 | HIGH | Every transient executor error blocks the ticket permanently (no retry budget; the `-fallback` lane is never tried automatically); "repo busy" blocks instead of waiting. | A C2 + B E4 | VERIFIED / B-RAN | 2, 7 |
| F08 | HIGH | No total executor cap; agent-started background processes survive the run; review session directories are never deleted (≥684 KB each). | A P1, P3 + B PF2 | VERIFIED / B-RAN-OC | 4 |
| F09 | HIGH | Stage latency is hours: cron every 2 h, one lane per ticket, no chaining, batch waits for the slowest repo. | A P2 + B PF3, PF4 | VERIFIED / B-RAN | 8 |
| F10 | HIGH | A rejected review ends as `done`; nothing sends findings back to build. | B C4 | B-RAN; A VERIFIED the pump never chains | 7 |
| F11 | HIGH | One wrong SHA character or a missing file list discards a paid review; the dispatcher must paste the diff by hand. | A S6 + B C5 | VERIFIED / B-RAN | 7 |
| F12 | MED | Stuck detector blocks the fourth build after three successes and blocks same-named tickets in other repos. | B E3 | VERIFIED | 4 (before step 7) |
| F13 | MED | Continuing a ticket after a re-clone ignores `origin/opencode/<ticket>`; earlier work is invisible and the push is rejected after tokens are spent. | B E2 | VERIFIED / B-RAN | 2 |
| F14 | MED | Per-(repo × role) session drags old tickets into every prompt: 49 KB → 137 KB over six tickets. | B PF1 | B-RAN-OC | 4 |
| F15 | MED | Merge refuses repos without CI and default branches without a ruleset (which SABO's own doctor says GitHub Free cannot enforce on private repos). | B E7 | VERIFIED | 7 |
| F16 | MED | The per-repo lock is keyed on a path string: a symlinked workspace path yields a second lock for the same repo and lets a second executor in. | A C1, C7 | **REPRODUCED** | 8 (runner requirement) |
| F17 | MED | `doctor` accepts opencode 1.x; the wrapper needs v2 flags. | B E6 | VERIFIED / B-RAN | 5 |
| F18 | MED | Completed work is re-dispatched if the supervisor is killed before writing its marker (OOM on a small VPS makes this likely). | A C3 | VERIFIED | 8 (by construction) |
| F19 | MED | The test suite is not environment-deterministic: 5 sandbox cases fail without sudo; 7 suites fail as root without gitleaks. | A E10 + B | REPRODUCED / B-RAN | 4 |

### Should be fixed or deleted, not blocking

| ID | Finding | Source | Evidence | Plan |
|---|---|---|---|---|
| F20 | Governor is self-classification (`--action read-only` always allows); merge evidence is one forgeable TSV row. | A C4 | VERIFIED | 7 (delete) |
| F21 | Approval protocol: head bound before the fetch that moves it; phrase is an unanchored substring; replay ledger relocatable via env. | A C5, E4, E5 | VERIFIED | 7 (delete) |
| F22 | Sandbox group-sharing exposes `.git/hooks` and `scripts/` to the sandbox user; owner-side git runs without neutralising hooks. | A E1 | VERIFIED | Owner decision; moot if stripped |
| F23 | Ungated env seams in production paths. | A E4 | VERIFIED | 8 (no seams in runner) |
| F24 | `init` rewrites the tracked conf from a stale template. | A C6 | REPRODUCED | 8 (replaced) |
| F25 | A repo without a remote cannot run. | B PF5 | VERIFIED | 7 |
| F26 | Fail-open on a missing `conf-lib.sh`; `gh` 100-file cap; proxy forwards all methods; secret lint misses `LLM_KEY=`; `gh-agent.sh` can act as the owner; temp-file leak; SIGPIPE at ≥64 KB of paths. | A E6–E9, E11, E12 | VERIFIED | 7 (delete), scanner rule kept |
| F27 | Crash leftovers sit in a stash until a human acts; nothing resumes. | B E4 (partial) | VERIFIED | 7 |

### Design and usability (both audits)

17,000 lines of production shell and Python plus ~18,400 lines of tests to run one agent CLI · `exec-*.sh` share dozens of globals across files · ~10 TSV ledgers describe one task · about 30% of the run/commit chain is comments citing past audits · the same policy is repeated in four documents · 98,785 words of Markdown; ~10,400 in the 12 core boot files · dispatch is an 11-step procedure across ~15 scripts with exact-format markers · four tools to install by hand and 35 placeholders on first run · no Dockerfile · nothing drives intake unattended · product residue (`windmill`, `code-server`, Strapi runbooks) · exit code 64 means at least five different things · the repo is built by agent bots (396 commits in 7 days), a loop that rewards adding guards and never deleting them.

---

## 6. Consolidated plan

One PR per step. Write the failing test first. Use throwaway repos and local bare remotes. Steps 1–7 stay in Bash; step 8 replaces it.

| Step | What | Resolves | Source |
|---|---|---|---|
| **1** | **Strip wave 1.** Delete the 70 files (IDEAS, epics, ASSETS, COMMERCIAL, CONTRIBUTING, issue templates, `docs/PRODUCT.md`, `docs/RELEASING.md`, `docs/OPS_PACK.md`, all templates except `opencode-scope.json`, ADR-010–013, six skills, eight scripts with their tests). Fix dead links in `README.md`, `AGENTS.md`, `CHECKS.md`, `SETUP.md`, `scripts/README.md`. Remove the digest cron entry. | size | B |
| **2** | **Work must never get lost or lock a repo.** Save HEAD before spawn; if the agent moved it, `reset --soft` and use the normal scan-and-commit path; if clean but ahead of remote, range-scan and push; success requires remote SHA = local SHA. Branch order: local, then `origin/opencode/<ticket>`, then base. On a refused commit save a `0600` patch in the run dir, reset, return to base, mark `failed`. Lockfiles do not count toward limits; limits become warnings; junk refusal only for `node_modules`, `__pycache__`, `.DS_Store`; secret-name refusal only for real secret files. | F02, F03, F04, F13 | B; limits relaxed per B |
| **3** | **Verify gate with repair turns.** After the agent exits, run the repo verify command; on failure send the last 100 lines back to the same session; maximum 2 repair turns, then `failed`. No verify command: result is `UNVERIFIED`, never `done`. | F01 | B |
| **4** | **Limits, cleanup, sessions, detector.** `MAX_PARALLEL` default 1. Tag each run with an env ID and kill leftover processes carrying it. Delete session data 7 days after a ticket closes. Per-ticket session and directory (repair turns keep context). Delete `stuck-detect.sh`; count consecutive failures per repo + ticket, stop at 3, reset on success. Make the sandbox tests skip when `sudo -n true` fails. | F08, F12, F14, F19 | B |
| **5** | **Two small operational fixes.** `curl --connect-timeout 5 --max-time 20` in `quota-meter.sh`, and run the refresh outside the pump lock or under `timeout`. Pin `@opencode/cli@2.6.7`; `doctor` checks that `opencode run --help` lists `--standalone`. | F06, F17 | this audit; B |
| **6** | **GATE 1.** Run 5 real tasks on 2 real repos. Record success, tokens, minutes and human touches. Continue only if at least 4 reach a correct PR. | — | B |
| **7** | **Repair loop and strip wave 2 (same PR).** `rejected` starts a repair turn with findings, then verify, then a new review; maximum 2 rounds. The wrapper injects the diff and binds the verdict itself; the reviewer returns only `approved`/`rejected` plus findings. When opencode gives up: restore partial work, try the `-fallback` lane once, then stop. Delete the brief lint and `owner-confirm`. Use local verify at the exact SHA as merge evidence; open the PR, owner merges. Allow local-only repos. Delete: `role-scope`, `brain-builder-scope`, `record-verdict`, `check-pr-provenance`, `check-review-model`, `delivery-receipt`, `release-guard`, `auto-merge-deps`, `owner-confirm`, `orchestrator-governor`, `orchestrator-jobs`, `token-scope-check`, `brief-fence`, `exec-user-setup`, `model-proxy`, `executor-mode`, `audit-lane-dispatch`, `demo`, the ticket system (one webhook call instead). | F05, F07, F10, F11, F15, F20, F21, F25, F26, F27 | B |
| **8** | **Runner.** `sabo add`, `run`, `status`, `log`, `retry`, `worker` (foreground loop, 5-second poll, restarted by the container). One SQLite file with `tasks` and `runs`. One `sabo.toml`. Result line `verify=… review=… pushed=… pr=…`, never a bare `done`. **Runner requirements carried from audit A:** one repo identity (`git-common-dir` + `pwd -P`) for locks, queue keys and ledgers; compare-and-set on status with a start journal; no test seams or binary overrides on production paths; `MAX_PARALLEL` enforced in code. Write the black-box tests from steps 2–7 first; the runner must pass them before any Bash in wave 3 (`repo-queue`, `queue-pump`, `pump-*`, `queue-supervisor`, `dispatch-guard`, `dispatch-rules`, `ledger-lib`, `exec-*`, `opencode-exec`, `pr-*`, `init`) is deleted. | F09, F16, F18, F23, F24 | A + B |
| **9** | **GATE 2.** Repeat gate 1 with 10 tasks. Tag `v1.0.0` only if at least 8 reach a correct PR with no manual git repair. | — | B |

**Do not add before v1:** more guards, ledgers, ADRs, lanes, skills or model rows (B), and no LangGraph-style middleware chain, sandbox-provider abstraction, web stack, or multi-harness support (A).

**Keep (both audits):** both secret scanners (add a name rule for `*KEY=`), the per-repo lock, the plan-lane read-only config, the plan integrity check, the run timeout, the base-branch guard, `quota-meter.sh` (after step 5), `PLATFORM.md`, `BUSINESS.md`, a short `AGENTS.md`, and the skills `caveman`, `ponytail`, `ponytail-review`, `frontend-design`, `webapp-testing`, `qa-only`.

---

## 7. Decisions for the owner

| # | Decision | Options | Recommended default |
|---|---|---|---|
| 1 | **Security posture** | (a) B: strip proxy and sandbox user; the agent can read model and GitHub keys inside the container. (b) A: container per dispatch plus the key-injecting proxy, after fixing the git-hook exposure. | **(a) for v1**, with the GitHub token scoped to the work repos and no production credentials in the container. Move to (b) only if untrusted repos are ever run. |
| 2 | **Auto-merge to `dev`** | per repo, on or off | **Off** (PR only) until gate 2 passes. |
| 3 | **Orchestrator** | keep `dsh` as a required seat, or make it optional (`dsh` or any agent calls the same six `sabo` commands; a plain shell works without it) | **Optional.** It removes one installed binary and one point of drift. |

---

## 8. Corrections to audit A

- **Missed entirely:** B's C1, C2, C3, E1, E2, E6 and E7. All are verified above. C1 is the most important finding in either audit.
- **Wrong:** A's queue reviewer called `stuck-detect.sh` "sound". Retracted (§4.1).
- **Overstated:** A's "after" rating of 7.8. Replaced by 6.8, gated (§4.5).
- **Mis-framed:** A treated a remote-less repo as correct fail-closed behaviour. It is a blocker for the goal (§4.8).
- **Stand unchanged, re-verified on a fresh clone:** A's lock bypass (reproduced again), git-hook exposure, governor and approval findings, env seams, `init` drift, slug collision, re-dispatch after a supervisor kill, and the ShellCheck baseline.

---

## Appendix — Evidence by harness

| Evidence class | Count in register | Note |
|---|---|---|
| Reproduced by A on this clone | F05, F06, F16, F24 (+ §3.3) | Commands in A's Appendix A still apply |
| Verified by A by reading the cited lines | F01–F04, F07, F09, F12, F13, F15, F17, F20–F27 | |
| Run by B with real opencode 2.6.7 and a mock model | F08 (orphan processes), F14 (prompt growth) | A had no opencode and could not repeat these |
| Not tested by either audit | real providers, model output quality, `dsh`, live GitHub PR/merge, RAM use | This is why the forecast is capped and gated |
