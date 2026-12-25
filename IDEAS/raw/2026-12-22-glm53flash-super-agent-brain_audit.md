---
subject: spiros3p/super-agent-brain
commit: 16387826f9cdbfdf5a696996a18e42e5da84303
audit_date: 2026-12-22
findings_total: 30
findings_major: 7
findings_minor: 23
companion_document: super-agent-brain_audit.docx
prior_review_consolidated: 2026-11-25 Improvement Playbook (pre-rename super-agent-workspace)
consolidation_result: 10 still-valid takes (C1-C10) folded into roadmap; 3 absorbed; 2 superseded
---

# Super Agent Brain — External Audit, Improvements & Feature Roadmap

Design-coherence, enforcement-quality and security review of the platform orchestrator workspace.

- **Subject:** github.com/spiros3p/super-agent-brain @ 1638782 (2026-12-22)
- **Scope:** 22 governance docs · 11 ADRs · 8 runbooks · 17 skills · 56 scripts
- **Method:** full-file read, cross-document consistency, script-level review
- **Verdict:** strong overall; one architectural gap (M1, unenforced quota ladder) plus mechanical hardening and provenance fixes

## 1. Executive Summary

This report audits the super-agent-brain repository — the project-agnostic evolution of the Freddo Buddy platform orchestrator — at commit 1638782 (2026-12-22). The audit covered all 22 root governance documents, 11 Architecture Decision Records, 8 runbooks, 17 bundled skills, 56 enforcement and utility scripts, 19 opencode lane model files, 3 dsh model patches, the offline CI suite, and the templates tree. Every finding below cites a file; nothing is speculative.

Overall verdict: the workspace is in strong shape and has matured well beyond the original design. The routing layer is fully self-consistent — all 11 lanes match ROUTING.md exactly in model, agent and variant, and a repo-local validator (check-model-routing.sh) mechanically enforces that parity, including the cross-family reviewer-diversity rule and the paid-provider ban. The script layer is unusually disciplined for a shell-based harness: fail-closed exit codes, atomic writes, PID liveness pinned to /proc start times, and a provenance-gated PR pipeline that three internal audit rounds have already hardened. No real secrets, credentials or internal hostnames are committed; the repository is safe to be public.

The audit's headline finding is a single architectural gap with real consequences: the documented quota ladder (80% lane demotion, 95% nvidia-only, queue-on-exhaustion) exists only in prose. quota-meter.sh is a reporting tool with exit codes; no script consumes those exit codes at dispatch time, so quota enforcement is an LLM-side convention the orchestrator can forget under load — precisely the failure mode the deterministic-guardrail philosophy was built to prevent. The remaining findings are smaller: four fail-open corners in monitoring scripts, one API key exposed in curl argv (host ps visibility, not a repo leak), provenance gaps for five vendored skills, and a set of dead-code and duplication nuisances. Section 6 proposes the feature roadmap: a quota-gate wiring into dispatch-guard, a state-dir self-audit check, capacity scheduling for the queue, and a security hardening pass, each specified to the script that should implement it.

## 2. Subject and Method

Audited object: the public repository spiros3p/super-agent-brain at head commit 1638782, cloned read-only. The workspace is a plug-and-play multi-repository platform orchestrator: a markdown brain, a dsh orchestrator seat, opencode executor seats, per-lane model routing, deterministic shell guardrails, a zero-worktree queued execution model, and a website product line with designer/build/tester/review role separation.

**Table 1: Audited inventory (measured from the clone)**

| Area | Count | Contents |
|---|---|---|
| Root + docs governance | 22 files | README, INIT, ORCHESTRATOR, ROUTING, AUTONOMY, CHECKS, SERVICES, PLATFORM, BUSINESS, ARCHITECTURE, DEPLOY, ACCESS, COMMS, RISK-LOG, LESSONS, ATTENTION, GLOSSARY, SETUP, FIRST_BOOT, AGENTS, OPS_PACK, ORCHESTRATOR_GUARD |
| ADRs / runbooks | 11 / 8 | ADR-001 brain-over-seats through ADR-011 website roles; RB-001..006 + QUEUE_PUMP_CRON |
| Skills | 17 dirs | 13 platform + 4 vendored (frontend-design, webapp-testing, qa-only, i18n-localization) |
| Scripts | 56 files | 52 shell + 4 python; 15 offline test suites in run-tests.sh plus tests/ and fixtures |
| Model configs | 22 files | 19 opencode lane JSONs (10 lanes + fallbacks + smoke), 3 dsh model ymls |
| Templates / tools / CI | 10 + 3 + 1 | 5 templates, 3 tool guides (GSC, REMOTE_RUNNER, SEARXNG), offline-suite.yml |

Method: every governance document was read in full; the script tree and the skills/configs tree were each audited by a dedicated read-only reviewer with instructions to cite file:line for every claim; the quota-enforcement claim was verified directly by grepping every consumer of quota-meter.sh across the repo; counts and figures in this report were measured with grep/find/wc against the clone, not estimated. Findings are graded: major (breaks a stated invariant or has real operational consequence) and minor (hygiene, dead code, drift risk).

## 3. Design Coherence: What Has Matured Well

### 3.1 Routing layer is fully self-consistent

All eleven lanes — orchestrator loop (dsh), planning, decisions, audits, build, designer, tester, architect, review, seo, and the free-Zen smoke lane — match ROUTING.md exactly across four artifacts: the README table, ROUTING.md itself, the 19 opencode/models/*.json lane files, and the 3 dsh/models/*.yml patches. check-model-routing.sh re-derives the table from the lane files and fails on mismatch, reviewer-builder family diversity, missing transports, and any paid opencode-direct/Zen model string. The zero-cash invariant held under audit: every route resolves to opencode-go (subscription), free Zen (smoke lane only), or nvidia NIM (free), and the allowlists in dispatch-guard.sh, opencode-exec.sh and remote-opencode-exec.sh reject everything else.

Two design evolutions since the original Freddo Buddy routing are worth naming: the review lane primary moved to glm-5.3-flash with kimi-k3.1-pro as the hard-lane fallback, and the flagship discipline now applies to any lane resolving to gemini-4-argon, not just architect. Both are documented in ADR-003 and enforced in dispatch-guard.sh. The muse-ember-1.1 / minimax-m4 / step-5 spread across lanes is a sound cost ladder: throughput models on routine work, reasoning models gated behind a reason flag.

### 3.2 The enforcement philosophy is real, not aspirational

The template's strongest asset is that its guardrails are mostly code, not prose. The governor/dispatch/ledger loop (docs/ORCHESTRATOR_GUARD.md) is a genuine three-layer design: orchestrator-governor.sh classifies every intended direct action and denies task work with the exact executor command to run instead; dispatch-log.tsv is the evidence ledger the governor consults before allowing a merge or transport; forged state directories cannot mint evidence because the governor reads the platform log in production (OPENCODE_EXEC_STATE is honored only under GOVERNOR_ALLOW_TESTS=1). The PR pipeline is layered the same way: pr-create.sh stamps a fail-closed Agents and models footer, check-pr-provenance.sh audits merged PRs against the dispatch log, role-scope.sh enforces per-role path scope from the committed .opencode-scope.json, and pr-merge.sh pins the scanned head SHA at merge time — the TOCTOU lesson from LESSONS.md, adopted with a test that proves it.

The zero-worktree queue (ADR-009) is similarly well-built: one local executor globally via flock, one active task per repo, review-first drain order, a 500MB memory floor before spawn, and the spawned-executor lock-inheritance bug (PR #18) fixed and pinned by a dedicated test section. The LESSONS.md ledger — two rows, both with contrast evidence and a recheck date — is exactly the evidence-gated self-improvement loop designed originally, actually used.

### 3.3 The brain documents agree with each other

Cross-document consistency held up under direct comparison: ORCHESTRATOR.md's operating loop matches AGENTS.md's operator contract and the governor's 3-step loop; AUTONOMY.md's L2-dev gates match DEPLOY.md's dev flow step by step; COMMS.md's ticket categories match the ticket.py categories in code; the never-list matches the owner-only actions in ACCESS.md; CHECKS.md's U10/U11/U13 map to real scripts that exist and are tested. The [FILL: ...] markers that remain in INIT.md, PLATFORM.md, BUSINESS.md and SERVICES.md are intentional template placeholders awaiting SETUP.md population, correctly confined to user-specific content. The website product line (ADR-010/011, project-lifecycle skill, templates, OPS_PACK) is a coherent sub-system: demand-spec gate, stage-roadmap gate, role separation with scope enforcement, fork freeze at template SHA, and a per-fork ops pack.

## 4. Findings

Thirty findings total: seven major, twenty-three minor. Every finding is stated with file and fix; severities reflect consequence against the repo's own stated invariants (fail-closed, zero-cash, one mechanism per concern).

### 4.1 Major findings (7)

#### M1 — quota ladder not implemented in code
- **Severity:** major
- **Location:** `scripts/quota-meter.sh`; `scripts/dispatch-guard.sh`; `scripts/queue-pump.sh`
- **Issue:** The documented quota ladder (80% demotion, 95% nvidia-only, queue-on-exhaustion) is not implemented anywhere. quota-meter.sh only reports and exits; no script consumes its exit codes at dispatch time, so quota enforcement is LLM-side convention only.
- **Fix:** Wire a quota check into dispatch-guard.sh preflight (and queue-pump spawn): exit 2 = demote lane per ROUTING.md, exit 3 = refuse non-nvidia dispatch. Fail closed when the meter itself errors.

#### M2 — fail-open when ripgrep is missing
- **Severity:** major
- **Location:** `scripts/check-model-routing.sh:14-19`
- **Issue:** Missing rg (ripgrep) makes both reasoningEffort checks silently pass — fail-open in the very script that guards routing integrity; CI does not install ripgrep either.
- **Fix:** Add `command -v rg` check that errors out (exit 64) when absent.

#### M3 — API key visible in curl argv
- **Severity:** major
- **Location:** `scripts/quota-meter.sh:48-52`
- **Issue:** API key passed as `-H "Authorization: Bearer $KEY"` in curl argv — visible in host ps output for the request lifetime. remote-opencode-exec.sh already demonstrates the correct stdin `-K -` pattern.
- **Fix:** Switch to `auth_config | curl -K -` so the key never appears in argv.

#### M4 — absent supervisorctl reads as "stopped"
- **Severity:** major
- **Location:** `scripts/executor-mode.sh:28-31`
- **Issue:** svc_state returns "stopped" when supervisorctl is absent, so ensure-local claims a web service is stopped with zero evidence — contradicting the function's own fail-closed comment.
- **Fix:** Return "unknown" and make web_stop_if_running refuse to act on it.

#### M5 — pr-notify uses ambient gh identity
- **Severity:** major
- **Location:** `scripts/pr-notify.sh:9`
- **Issue:** Uses bare gh (ambient owner auth) instead of scripts/gh-agent.sh like every other PR operation — breaks the bot-identity invariant and can act as the human owner.
- **Fix:** Route through gh-agent.sh or pass GH_AGENT through explicitly.

#### M6 — five vendored skills lack provenance rows
- **Severity:** major
- **Location:** `.agents/SKILL_SOURCES.md`
- **Issue:** grilling, grill-me, ponytail, ponytail-review, caveman are vendored without provenance rows, violating SKILL_SOURCES.md's own stated policy (upstream repo, pinned commit, verified license per skill).
- **Fix:** Add provenance rows with upstream URL + commit + license, or drop the skills.

#### M7 — orphaned license file
- **Severity:** major
- **Location:** `.agents/skills/productivity-LICENSE`
- **Issue:** Stray MIT license file at the skills root, referenced nowhere (zero grep hits for "productivity") — evidently the grilling/grill-me upstream license, orphaned.
- **Fix:** Move into the grilling/grill-me directories (or delete) and reference it from the provenance table.

### 4.2 Minor findings (23), grouped by theme

**Fail-open corners (4)**
- `scripts/queue-pump.sh:68-72` — mem_ok passes when `free` is missing; treat missing free(1) as park or log loudly.
- `scripts/executor-mode.sh:28-31` — supervisorctl absence (see M4).
- `scripts/check-model-routing.sh:14-19` — rg absence (see M2).
- `scripts/remote-opencode-exec.sh:283-292` — accepts messages with no completion marker as complete (documented backward-compat edge).

**Quota-meter robustness (2)**
- String percent ("82.5") breaks jq floor and dies with exit 2 instead of the documented codes — coerce with tonumber.
- jq presence unchecked — add `need_cmd jq`.

**Concurrency (2)**
- `scripts/record-verdict.sh` — verdicts.tsv appends and reads without flock (partial-row risk at merge gate).
- queue-supervisor vs queue-pump duplicate the 4-field sidecar writer format — single-definition it in queue-lib.sh.

**Duplication / drift (5)**
- The lane/model allowlist guard logic is hand-copied in dispatch-guard, opencode-exec, remote-opencode-exec (comments even say "matches opencode-exec.sh").
- CUSTOM_PROVIDERS awk parser duplicated in 4 files.
- WORKSPACE_SLUG comment parsing in 6+ files.
- `role_lane_matches()` dead in role-scope.sh.
- `ticket_lib.py` unescape() dead.

**Hygiene / docs (10)**
- `pr-merge.sh` review_field parses JSON with a sed regex (use jq).
- `opencode-exec.sh` requires jq without a presence check.
- `dispatch-guard.sh` runs `git remote set-head` (network) on every local dispatch — move to opencode-exec's fetch step.
- auto-merge-deps.test.sh stubs pr-merge so the production chain is never exercised end-to-end.
- scripts/README.md run-list omits audit-lane-dispatch.test.sh and queue-supervisor.sh.
- bootstrap.sh prints SKIP noise on non-dir|remote lines and mishandles CRLF.
- check-brief-secrets.sh word patterns hit innocent prose (require a secret-looking value).
- family() in check-model-routing.sh lacks glm/step-5-preview patterns so a GLM builder + GLM reviewer pair could evade the diversity check.
- remote-opencode-exec LAST_FETCH_SID/MAIN_DIR SID state written never read; reply_permission/reply_form/cancel_form unreachable from CLI.
- root .opencode-scope.json platform:true leaves the brain's own scripts without a build-path gate (intentional ADR-011 exception, worth an explicit SECURITY note).

## 5. Verification of Key Claims

1. **Zero-cash invariant:** every lane file, dsh patch, allowlist and lane JSON in the repo resolves to opencode-go/*, nvidia/*, or the single documented free-Zen exception (opencode/deepseek-v4.1-flash-free, smoke lane, plan agent). grep for opencode-direct and paid Zen strings returns only rejection code. **Held.**
2. **Reviewer diversity:** build (muse-ember-1.1) vs review (glm-5.3-flash) differ in family; check-model-routing.sh enforces it mechanically, and the fallback chain skips same-family rungs per ADR-005. **Held** — but see the family() gap in 4.2: the pattern list lacks glm and step-5-preview, so a future GLM-on-GLM configuration would not be caught. Fix is one line.
3. **Quota guard:** ROUTING.md documents warn-at-80/critical-at-95 windows and the ORCHESTRATOR.md preflight says to re-check quota-meter.sh before flagship dispatches — but the check is advisory prose, and the README's fallback ladder table documents demotion behavior no script performs. The meter's exit codes (2 at warn, 3 at critical, 4 on error) are consumed by nothing except the FIRST_BOOT stop rule and the digest's human-readable table. **Claim not enforced in code — this is finding M1.**

## 6. Improvements

### 6.1 Priority fixes (do these first)

The priority order follows consequence: M1 closes the gap between the template's philosophy and its biggest unguarded invariant; M2/M3/M4/M5 are small, mechanical hardening fixes; M6/M7 make the vendoring policy true again. None of the seven majors is hard to fix — that is the good news. Each is scoped to a single file or a single policy table, and the repo's own test discipline means each fix can land with a test in the same PR, following the LESSONS.md evidence pattern.

Test coverage is the load-bearing reason these fixes can be trusted once made: of the 19 enforcement-critical scripts, 11 already have a dedicated offline suite, and the suite list in run-tests.sh runs them in CI on every push. The untested side is dominated by the quota and notification scripts — exactly where this audit found the parsing and identity bugs (M3's key exposure, the string-percent exit-code collision, pr-notify's ambient gh). Adding quota-meter.test.sh and pr-notify.test.sh alongside the M-fixes closes the loop: fix, test, evidence, done.

**Dedicated-test coverage across the 19 enforcement-critical scripts**

| Coverage | Scripts |
|---|---|
| With a dedicated test (11) | check-model-routing, role-scope, check-adr-refs, dispatch-guard, opencode-exec, repo-queue, queue-pump, release-guard, check-brief-secrets, executor-preflight, auto-merge-deps |
| No dedicated test (8) | quota-meter, pr-notify, digest, dsh-orchestrator, orchestrator-governor, gh-agent, pr-merge, queue-supervisor |

1. **M1 — wire the quota gate:** add a quota subcommand or inline check to dispatch-guard.sh preflight that runs quota-meter.sh, maps exit 2 to lane demotion (use the lane's fallback file) and exit 3 to nvidia-only-or-queue, and appends the switch to a quota-switch log the U8 check already watches. Fail closed on exit 4 (meter error) for flagship lanes, warn-and-continue for cheap lanes. Add quota-meter.test.sh — the enforcement scripts without a dedicated test are exactly the ones this audit found bugs in (string percent parsing).
2. **M2/M3/M4/M5 — the mechanical hardening set:** rg presence check; curl -K - for the quota key; unknown-not-stopped for svc_state; gh-agent.sh routing in pr-notify. Four one-file diffs, each with a regression test.
3. **M6/M7 — provenance:** five rows in SKILL_SOURCES.md (grilling, grill-me, ponytail, ponytail-review, caveman) with upstream URL, pinned commit, license; move or delete the orphaned productivity-LICENSE. The repo's public status makes license provenance the one hygiene item with legal weight.

### 6.2 Structural improvements

1. **Extract the shared libs.** The lane/model allowlist guard, the CUSTOM_PROVIDERS parser, the WORKSPACE_SLUG parser, and the sidecar-writer format each live in 3-6 hand-copied places. The repo already proved the pattern with queue-lib.sh: single definition, sourced everywhere, tested once. Do the same for a routing-lib.sh (allowlist + lane resolution) and a conf-lib.sh (workspace.conf parsing). This is the cheapest long-term correctness insurance available — every duplication site is a place a future edit silently diverges.
2. **A state-dir self-audit check (new CHECKS.md U14).** The .opencode-exec/ state directory (dispatch-log.tsv, repo-queue.tsv, verdicts.tsv, locks, sidecars) is now load-bearing governance evidence: the governor and merge gates read it to authorize actions. A zero-token weekly awk check that flags orphaned locks, rows without resolvable tickets, queue entries older than N days, and dispatch-log rows whose lane does not exist in opencode/models/ would catch drift before it mints or blocks evidence. Runs on cadence like U10/U11, evidence link in the row, park-on-fail — the established check lifecycle.
3. **Capacity and failure budget for the queue.** ADR-009's queue is correctness-first (review-first drain, 1 executor, memory floor) but has no throughput awareness: no queue-depth history, no per-lane dispatch latency, no age-based escalation when a ticket waits beyond its priority class. A zero-token append to the digest (queue depth + oldest-ticket age per repo) plus a parked-escalation rule in CHECKS.md would surface starvation the same way the quota snapshot surfaces spend — as a fact in the daily digest, not a surprise.

## 7. Additional Features: Roadmap

Feature proposals below are graded by how well they serve the template's two governing principles — attention economy (take as little human attention as possible) and facts before tokens (deterministic scripts and CI produce facts; models only decide and generate). Each names the integration point in the existing architecture so nothing here requires re-architecture. Priorities: P1 ships now alongside the M-fixes; P2 next; P3 when the earlier items are done.

### 7.1 P1 — quota-gate + evidence layer (closes M1 with product value)

The quota gate from 6.1 becomes genuinely useful when its switches become evidence: append each quota-triggered lane switch to a .opencode-exec/quota-switch.tsv row (timestamp, lane, from-model, to-model, window, percent) and let the U8 digest aggregate it. Two benefits beyond enforcement: the weekly report shows demotion patterns per lane (which lanes burn budget fastest — data for re-routing decisions), and quota-blind spots become visible when a window hits 95% with zero logged switches (means the gate is being bypassed). The same row format serves the cost story: tokens-avoided via queueing vs tokens-spent, per lane, zero-token to compute.

### 7.2 P1 — remote runner as a second seat class

remote-opencode-exec.sh is the strongest sleeper asset in the repo: a protocol-complete remote executor with health-gated priority routing, SHA-verified pushes and 20+ API-shape fixtures. Its current scope is build + read-only audits/architect. Extending the remote lane allowlist to designer/tester/review (review is read-only; the remote plan agent already cannot edit) turns the VPS into an overflow seat for the exact lanes that contend with the single-local-executor lock. The governor evidence ledger already treats local and remote dispatch identically — dispatch-log rows carry the lane and ticket either way — so no governance change is needed, only a dispatch-guard allowlist edit plus fixture-backed tests for the remote review handoff (the fixture review-handoff.diff/json already exist and are unused).

### 7.3 P2 — digest as a single structured artifact

digest.sh currently emits a read-only prompt for a headless dsh session. The attention-economy upgrade is to make the daily digest a deterministic, structured report — a small python (ticket_lib.py is already there) that renders TICKETS.json + queue depth + quota snapshot + check evidence into one markdown block the model session only summarizes if needed. Most days the digest then costs zero model tokens: the facts stand on their own, and the model layer is reserved for the days something needs interpretation. This is the facts-before-tokens principle applied to the one artifact the human reads daily.

### 7.4 P2 — decision index with machine-readable status

DECISIONS/README.md is a hand-maintained table; ADR files are prose. A one-line machine-readable status header per ADR (status: accepted/superseded/challenged, date, supersedes:) plus a zero-token checker (awk, in the same spirit as check-adr-refs.test.sh which already pins ADR cross-references) gives three things: CI-detectable status drift, a digest line when an ADR flips status, and a provenance-clean way for the orchestrator to cite "the ADR that wins" in ARCHITECTURE.md's existing rule. Cheap, aligned, and it hardens a file the whole governance story leans on.

### 7.5 P2 — a skills drift check (U15)

PLATFORM.md's consistency checklist item 4 says child-repo skill copies must match the platform skills source — but the drift check runs only during the manual alignment audit. A zero-token U15 check that hashes each .agents/skills/<name>/SKILL.md (and the vendored LICENSE files, which would have caught the orphaned productivity-LICENSE immediately) against a committed manifest turns the manual audit's most tedious item into a cron fact. The check-catalog-review skill already exists to review evidence and propose tuning PRs — this gives it a new row with the cheapest possible evidence column.

### 7.6 P3 — fork fleet telemetry

The website product line is designed as one template, many forks. As the fork count grows, the per-fork facts the OPS_PACK demands (template SHA frozen per fork, Pages deploy status, CMS binding state, quota share) are maintained per-repo by hand. A fleet script (zero tokens: git + gh run list + file reads against the local clones) that renders one fleet table — fork, template SHA vs current template HEAD (drift!), last deploy, last backup drill, open tickets — into the weekly digest is the natural OPS_PACK companion. The fork-ADR-lite already stamps the template commit SHA; the fleet table just reads those stamps and compares. This is the only P3 item that scales with the business rather than the codebase.

### 7.7 P3 — adoption track: a FREDDO.md case study

The repo is a template now, but its origin is a real deployment (ours). A short docs/CASE_STUDY.md — the Freddo Buddy nine-repo deployment, its routing table evolution, the quota events that shaped the guard design, and the three internal audit rounds as a timeline — would serve two purposes: it gives adopters a worked example of SETUP.md-to-production with real numbers, and it gives the template its regression baseline: the case study is the executable answer to "does this brain actually run a platform". Keep it to facts citable from this audit and the public commit history; no invented metrics.

## 8. Consolidated Prior-Review Takes (2026-11-25 Improvement Playbook)

A previous review of this platform (pre-rename `super-agent-workspace`, 2026-11-25 baseline: five-category mean 7.2) proposed a 26-item improvement playbook. This section consolidates every **still-valid** take from that playbook into this audit's roadmap, after re-verifying each one against the repo at commit 1638782 (2026-12-22). Status per item: **valid — folded in** (C1-C10), **absorbed** (repo already did it), or **superseded** (repo's design moved past it).

### 8.1 Cross-check results

| Playbook take | Status @1638782 | Evidence |
|---|---|---|
| Aggregate test runner (old §4.1) | **absorbed** | `scripts/run-tests.sh` runs 20 offline suites, exit non-zero on failure; wired into `.github/workflows/offline-suite.yml` |
| CI workflow + badge (old §4.2) | **half-absorbed** | CI exists (push/PR on main+dev, checkout/setup-python pinned by SHA); **no README badge, no shellcheck/ruff/py_compile stages** — still-valid residue → C1 |
| shellcheck gate + strict mode (old §2.1/2.2) | **valid** | All five named scripts (`gh-agent.sh`, `pr-create.sh`, `pr-notify.sh`, `ticket.sh`, `tickets-remind.sh`) still lack `set -euo pipefail`; 13 of 50 scripts lack strict mode; zero shellcheck findings cleared, zero tags → C1 |
| Split the 1,055-line executor client (old §2.3) | **valid, worse** | `remote-opencode-exec.sh` now **1,391 lines** (was 1,055) — seam split with fixtures as contract still applies → C2 |
| Generate model configs from ROUTING.md (old §2.4) | **valid** | No `generate-model-configs.sh`; 19 opencode JSONs + 3 dsh ymls still hand-maintained in parallel; `check-model-routing.sh` validates but does not generate → C3 |
| Python tier parity: pytest/ruff (old §2.5) | **valid** | No pyproject/pytest/ruff config anywhere; `ticket-lib.test.sh` exists but `ticket.py`, `autoclose-info-tickets.py`, `tickets_remind.py` have no pytest suite → C4 |
| README test table generated from runner (old §3.1) | **valid** | `scripts/README.md` is hand-maintained; it omits `audit-lane-dispatch.test.sh` (run by `run-tests.sh`) and `queue-supervisor.sh`; generation from the runner closes the drift permanently → C5 |
| Mermaid architecture diagram (old §3.2) | **valid** | Zero `mermaid` blocks in any .md file → C5 |
| CHANGELOG + tags + CONTRIBUTING/SECURITY (old §3.3/3.5) | **valid** | No `CHANGELOG.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`; 0 git tags. (Poetic: `release-guard.sh` itself enforces CHANGELOG.md existence at release time — the repo demands of forks what it does not yet keep.) → C6 |
| doctor.sh preflight (old §5.1) | **valid** | No `scripts/doctor.sh`; the proven anchor pattern (`executor-preflight.sh`) exists but is executor-scoped, not operator-scoped → C7 |
| Network-probe mode + verified-minimal profile (old §5.2) | **valid** | `check-model-routing.sh` has zero network/probe mode; no verified endpoint probing exists (matches this audit's M3-family gap: all model endpoints remain unverified) → C7 |
| Bootstrap to first boot in one command (old §5.3) | **half-absorbed** | `bootstrap.sh` exists but is clone/fetch-only from `workspace.conf`; no doctor step, no model-config generation, no printed next prompt → C7 |
| Scripted defaults mode for SETUP.md (old §5.4) | **valid** | SETUP.md remains five interview phases; no non-interactive defaults path → C7 |
| Demo platform as front door (old §5.5/§4.4) | **valid** | No `examples/` directory; no golden quickstart; 23 fixtures exist but are shape-happy only → C8 |
| Hostile-payload fixtures (old §4.5) | **valid** | Fixture names show zero corrupt/truncated/oversized/malformed payloads (only `-empty` variants) — M-grouped residue → C8 |
| Truth-in-models verification table (old §3.4) | **valid** | No per-slug verification-status column in ROUTING.md (governed by this audit's M-M6 family + §7.2 remote-verify) → C8 |
| Enable existing checks by default (old §6.1) | **superseded** | CHECKS.md now deliberately ships **every check disabled by default** — the human enables per-check in SETUP.md Phase 4; enabling by default would violate the current owner-gated design |
| Checks roadmap markers (old §6.1b) | **absorbed** | CHECKS.md `status = enabled` + cadence columns already implement enabled/roadmap state per check |
| ADR declaring dsh-superagent lineage (old §6.2) | **valid, renumbered** | No ADR or doc mentions `dsh-superagent` anywhere in the repo (grep clean); next free number is **ADR-012** → C9 |
| Every README claim testable (old §6.3) | **valid, folded** | Merges with this audit's claims-verification work (§5 verification posture); C1-C8 deliver the enforcement side → folded into C1/C5 |
| Risk-log producer on schedule (old §6.4) | **valid** | RISK-LOG.md remains a hand-maintained table with **zero log rows**; no scheduled producer exists → C10 |

### 8.2 Consolidated takes C1-C10 (agent-executable, with verify commands)

Each item below keeps the playbook's discipline: one unit of work, a definition of done, a verification command runnable in the repo root. Numbering C1-C10 is deliberately distinct from the audit's M/F findings to keep both citable in tickets and PRs.

- **C1 — shellcheck gate + strict-mode completion.** Fix warning-level findings, clear the SC2329-class style debt mechanically, then adopt `shellcheck -S warning scripts/*.sh` as a CI stage in `offline-suite.yml` (add the badge while there). Add `set -euo pipefail` + ERR trap to the 13 non-strict scripts, starting with the identity-critical five (`gh-agent.sh`, `pr-create.sh`, `pr-notify.sh`, `ticket.sh`, `tickets-remind.sh`) — the audit's M5 lands here too.
  - *Verify:* `shellcheck -S warning scripts/*.sh` exits clean; `grep -rL "set -euo pipefail" --include="*.sh" scripts/ | grep -v tests/` outputs nothing; CI green.
- **C2 — split the 1,391-line remote-exec client at its seams.** Extract session-create / poll / permission / review-handoff into a sourced library + thin subcommands; fixtures are the behavior contract. Note the audit's M-group dead-code findings (unreachable `reply_*`/`cancel_form` handlers, write-only SID state) should be removed or wired, not carried into the split.
  - *Verify:* `wc -l scripts/remote-opencode-exec.sh` materially smaller; `bash scripts/test-remote-opencode-exec.sh` passes unchanged.
- **C3 — generate model configs from ROUTING.md.** New `scripts/generate-model-configs.sh` renders all 19 `opencode/models/*.json` + 3 `dsh/models/*.yml` from the ROUTING.md table; extend `check-model-routing.sh` to fail when a committed file drifts from source. Kills the ~20-file parallel-maintenance drift risk the audit found duplicated allowlist logic aggravates.
  - *Verify:* `bash scripts/generate-model-configs.sh && git diff --exit-code opencode/models dsh/models` (no drift).
- **C4 — Python tier parity.** Add pyproject with ruff + pytest config; type-hint and pytest `ticket_lib.py` (identifier generation, timestamps, autoclose rules) and the reminder arithmetic in `tickets_remind.py`. Wire `ruff check` + `python3 -m pytest` as CI stages.
  - *Verify:* `ruff check scripts/` clean; `python3 -m pytest` green; both in `run-tests.sh` output.
- **C5 — generated verification table + one Mermaid diagram.** Make `scripts/README.md`'s suite list the output of a generator reading `run-tests.sh`'s suites array (currently omits `audit-lane-dispatch.test.sh` and `queue-supervisor.sh`); add one Mermaid diagram of the governor–dispatch–ledger loop and seat model in README (GitHub renders it natively).
  - *Verify:* every suite in `run-tests.sh` appears in the README table; `grep -rl 'mermaid' README.md` hits.
- **C6 — CHANGELOG.md + v0.1.0 tag + CONTRIBUTING.md + SECURITY.md.** Keep-a-Changelog format from v0.1.0, tag it; CONTRIBUTING documents the ADR/runbook/brain-file conventions and review-first process (the repo already follows it in practice — commit history shows one-PR-per-fix discipline); SECURITY.md points at `scripts/check-brief-secrets.sh` and the secrets policy in ACCESS.md.
  - *Verify:* `git tag -l` contains v0.1.0; all four files exist; CHANGELOG latest entry matches the tag.
- **C7 — doctor.sh + scripted defaults + bootstrap upgrade.** `scripts/doctor.sh` with pass/fail table: harness binaries present + version-checked, git identity, `workspace.conf` configured, routing files parse, optional `--network` flag probing each configured endpoint (reusing `executor-preflight.sh`'s pattern, pointing it at the operator). Add a non-interactive defaults path to SETUP.md (the five interview phases stay for customization); upgrade `bootstrap.sh` to run doctor and print the next agent prompt.
  - *Verify:* on a clean clone, `bash scripts/doctor.sh` runs, flags a missing binary; the scripted path completes without user input.
- **C8 — demo platform + hostile fixtures + truth-in-models.** Ship `examples/demo-platform/` (two tiny repos: a markdown site + a Python CLI with a deliberate bug) and an offline test driving the full loop intake → preflight → dispatch → review → release-guard. Add hostile fixtures (corrupt JSON, truncated arrays, missing required fields, oversized payloads) to `scripts/remote-opencode-exec.fixtures/`. Add a verification-status column to ROUTING.md: verified/unverified per slug + the probe command that verifies it.
  - *Verify:* quickstart test passes in CI with no API keys and no network; hostile fixtures exist and the suite passes; every ROUTING.md slug has a status.
- **C9 — ADR-012: lineage & provenance.** ADR-012 declares what derives from the dsh-superagent prototype (attention-economy philosophy, harness model), what is original (multi-repo brain, lane model, deterministic guards), and cites both repos. Fold the audit's M6/M7 (five vendored skills lacking provenance rows, orphaned `productivity-LICENSE`) into the same PR: provenance rows in `SKILL_SOURCES.md` and license-file cleanup complete the vendoring policy's own stated rule.
  - *Verify:* `DECISIONS/ADR-012*` exists linking both repos; every vendored skill row in SKILL_SOURCES.md carries upstream URL + commit + license.
- **C10 — risk-log producer.** A scheduled zero-token self-audit run (aggregate suite + doctor + a check-catalog review) whose output lands in RISK-LOG.md as a dated row — the producer the playbook designed, now implementable over `run-tests.sh` + `doctor.sh` + the U-checks the repo already ships.
  - *Verify:* RISK-LOG.md contains a dated entry produced by the run; the schedule exists in CHECKS.md.

### 8.3 Ordering note for the consolidated roadmap

Sequencing from the playbook still holds and merges cleanly with this audit's §6 feature roadmap and §9 order: C1 (shellcheck/CI) first as the compounding quick win; C7's doctor → C8's demo platform (a quickstart test cannot precede the doctor it exercises); C2/C3 structural work once the CI net exists; C9's ADR-012 + provenance rows as one PR; C10 rides the cadence. Where the two roadmaps overlap, prefer this audit's fix-first items (M1-M7) — they close invariant gaps; the C-items close packaging and verification gaps. Executing both lists takes the five-category mean from the 2026-11-25 baseline 7.2 toward the playbook's 8.8 target, with the M-fixes removing the architecture-score ceiling the playbook could not see from its vantage point.

## 9. Conclusion and Recommended Order of Work

The super-agent-brain template is a mature, unusually well-tested agent-workspace implementation: routing parity is mechanically enforced, the PR pipeline is provenance-gated end to end, secrets discipline is real, and the governance documents agree with the code that implements them. The three internal audit rounds visible in the commit history did genuine hardening work — the TOCTOU merge-gate fix, the queue-pump lock-inheritance fix, and the forged-evidence denial are all pinned by tests.

The audit's single material gap is the unenforced quota ladder (M1) — the one invariant that still lives in prose while every other invariant lives in code. Closing it, plus the four mechanical hardening fixes and the vendoring provenance rows, is a focused week of work that fits the repo's own one-PR-per-fix rhythm. The feature roadmap then compounds the existing strengths rather than adding new surface: the quota-switch evidence layer turns enforcement into observability; the remote-seat extension uses assets the repo already shipped and tested; the structured digest and ADR status index push more of the daily picture into zero-token facts; and the skills-drift and fleet checks extend the check catalog into the two places manual auditing is weakest. The consolidated prior-review takes (§8, C1-C10) slot alongside without conflict: C1-C6 are the packaging and hygiene layer (shellcheck/CI, monolith split, config generation, Python parity, generated docs, changelog/tags), C7-C8 the operator path (doctor, scripted defaults, demo platform, truth-in-models), C9-C10 the provenance and self-audit layer — with C9 deliberately folding the audit's M6/M7 provenance fixes into its single PR. Recommended order: M1 with its test first, then M2-M7 in the same batch, then C1 (the compounding quick win) and the P1 features riding the quota-gate work, then C7→C8, C2/C3, C4-C6, C9, C10, and the P2/P3 roadmap as the cadence absorbs them.
