# Epic: AGPL + commercial license, then GLM audit P0

Status: complete pending owner merge + tag (phase 1 PR #61 v0.2.0; extension
PR #69 v0.3.0; Batch A+B1-B8 landed; VERSION 0.4.0 + CHANGELOG promoted;
final whole-epic ponytail-review round before handoff).
Branch: `epic/audit-p0`. Feature branches PR into this branch; final
epic→main PR left for owner review + merge. Agent never merges epic→main.
Tagging: owner-gated per `docs/RELEASING.md` (v0.4.0 at F3, after owner merges).

## Goal

1. **License**: SABO dual-licensed — community edition **AGPL-3.0-only**,
   commercial by separate agreement (no pricing published). Supersedes
   ADR-012 (keep MITNC-1.0).
2. **Audit P0** (`IDEAS/raw/2026-12-22-glm53flash-super-agent-brain_audit.md`
   §6.1 "do these first" + §9 order): close the remaining majors —
   M1 quota ladder wired into dispatch (IDEA-001 epic: 002/003/004),
   verifying/fixing M2–M5 residuals. M6/M7 already landed (productize S2);
   M3/M5 verified already-fixed during planning (see Verification below).

## License structure (Qwen consultation, adopted)

- `LICENSE`: full AGPL-3.0 text verbatim + header: copyright
  `SABO Contributors`, `SPDX-License-Identifier: AGPL-3.0-only`.
  `-only`, not `-or-later` (owner controls future versions; commercial
  side is a private agreement, no invented SPDX).
- `COMMERCIAL.md`: short stub — dual-license statement, §13/embed
  commercial use → contact (GitHub), **no pricing, no terms**.
- `CONTRIBUTING.md`: inbound=outbound clause — contributions submitted
  under AGPL-3.0-only AND project may license them under alternative/
  commercial terms (no CLA bot/signature files).
- v0.1.0 tag/release stays MITNC-1.0 forever (irrevocable grant);
  change lands on HEAD. License change = breaking for pre-1.0 →
  **v0.2.0** at epic end (`VERSION` bump + CHANGELOG promotion in F).
- **Trap**: `ideas-intake` is a verbatim port from an unlicensed upstream
  (no LICENSE found) — cannot ship in an AGPL work. L2 clean-room rewrites
  it locally before epic→main merge. MIT/Apache vendored skills are
  one-way compatible into AGPL; upstream notices retained.
- Forks: snapshots under MITNC keep it; post-change HEAD forks are AGPL;
  releases don't bump fork pins (RELEASING step 5). One ADR sentence.

## Steps (each = one feature PR into `epic/audit-p0`)

| # | Step | Size | INDEX | Depends |
|---|---|---|---|---|
| L1 | License switch: LICENSE (AGPL text), COMMERCIAL.md stub, ADR-014 (supersedes ADR-012; ADR-012 status→superseded, DECISIONS/README rows), README license section+badge+claim row, PRODUCT.md license mention, CONTRIBUTING inbound clause, CHANGELOG `[Unreleased]` Changed entry, SKILL_SOURCES AGPL-compatibility note, INDEX: close IDEA-053 (decided) + refresh Start-next (remove 053 pick, insert next eligible), IDEA-029 note (pricing still deferred) | S/M | 053, 029 | — |
| L2 | `ideas-intake` clean-room rewrite: rewrite SKILL.md AND upstream-derived evals (`evals/evals.json` copies upstream text in 2 of 3 evals — rewrite/drop those) in own words preserving behavior (INDEX mechanics, statuses, formats); provenance row → local clean-room (date, upstream mechanics lineage, license n/a local); stale "mechanics verbatim" records updated (SKILL_SOURCES row; ADR-013 gets dated addendum — body locked); MANIFEST regen; evals still valid against rewritten skill | M | 048-adjacent gap | L1 |
| M1a | Quota snapshot writer: `quota-meter.sh --snapshot` (atomic tmp+mv to `<state>/quota-snapshot.tsv`); runnable from cron/pre-step, never inline in guard; extend quota-meter.test (stubbed endpoint seam) | M | 002 | — |
| M1b | Guard enforcement: dispatch-guard reads snapshot — ≥80% (exit2): refuse non-cheap lanes w/ fallback demotion hint; ≥95%: nvidia-only or queue; stale snapshot: fail-closed flagship, warn cheap; append `quota-switch.tsv` on refusal only; dispatch-guard.test cases | M | 003 | M1a |
| M1c | Pump park-not-block: queue-pump guard re-run quota refusal → park ticket (stays drainable later, clear park reason/marker) instead of `blocked`; queue-pump.test case | S/M | 004 | M1b |
| MV | M2–M5 verification batch: sweep remaining rg sites for fail-open (M2); confirm M3 curl `-K -` stdin key (already landed — evidence note), M5 pr-notify via gh-agent (already landed — evidence note); M4 in `executor-mode.sh` (`svc_state` absent→`unknown` already landed; remaining gap: `web_stop_if_running` must REFUSE to act when pre-state is `unknown` instead of attempting `sudo supervisorctl stop`; add `executor-mode.test.sh`); fix what's open + tests. Outcome: M4 fixed — unknown pre-state refuses (exit 1, stderr, no `sudo supervisorctl stop` attempted), `executor-mode.test.sh` + updated `test-executor-mode.sh` pin absent/stopped/running; M2 swept — 0 sites fixed, all already-safe (`check-model-routing.sh:28,35,40` presence `:20` + rc≥2 fail-closed, `doctor.sh:76` presence FAIL, no other production `rg` in `scripts/*.sh`); M3 verified — `quota-meter.sh:86-90` (`curl -K -`, key via stdin config, never argv; `quota-meter.test.sh:39-49` asserts argv-absence/stdin-presence); M5 verified — `pr-notify.sh:11-12` routes via `GH_AGENT_BIN` defaulting to `scripts/gh-agent.sh` (`pr-notify.test.sh:23-27,70-83` pins stub + default, bare `gh` never called); IDEA-006 residue — provider/task-class extracted in `dispatch-rules.sh`, remote lane allowlist still duplicated (`dispatch-guard.sh:147,151`, `remote-opencode-exec.sh:1141`), INDEX row narrowed, stays open | S/M | 006-adjacent | — |
| F | Final: VERSION 0.1.0→0.2.0, CHANGELOG `[Unreleased]`→`[0.2.0]` promote, epic→main PR (owner merges + tags) | S | — | all |

Already-fixed majors (verify in MV, do not re-implement): M2 rg
fail-closed in check-model-routing (audit F14), doctor binary presence;
M3 quota-meter `curl -K -` stdin auth (no key in argv); M5 pr-notify
routes via `scripts/gh-agent.sh`; M6/M7 provenance+orphan (S2).

## Out of epic

Audit §6.2 structural (routing-lib extract IDEA-006 — partially landed as
dispatch-rules.sh in productize S8; remainder only if MV finds drift),
§7.2 remote second seat (009 owner decision), §7.3 structured digest
(010), §7.4 ADR checker (011), §7.6 fleet telemetry (022), §7.7 case
study (023), C2 monolith split (013), C3 config generation (014),
C4 Python parity (015, deferred productize decision stands), quota
ladder beyond P0 scope, pricing/tier publication (029 stays deferred),
any new UI/services.

## Skills map

| Skill | Use |
|---|---|
| `ponytail` | Every build step: smallest complete change |
| `ponytail-review` | Standing reviewer (DeepSeek session) reviews every feature PR per §4 output contract |
| `executor-dispatch` | Per-step dispatch into epic branch |
| `ideas-intake` | INDEX row closures per landed step (053 at L1; 002/003/004/001 across M1/F) |
| `caveman` | ADR/COMMERCIAL/CHANGELOG/INDEX text |
| Qwen session (`nvidia/qwen4-35b-a3b#thinking`) | Owner-delegated concern answering (license structure done; further concerns routed there, not to owner) |

Reviewer of record: standing DeepSeek session
`ses_d4cf9b06effevIRGxSUcoSQfen` (`opencode-go/deepseek-v4.1-flash#max`),
same session whole epic. Builder = Muse via build lane.

## Risks

- L2 clean-room: must genuinely preserve behavior (INDEX format rules,
  statuses incl. no-done, dedupe, Start-next) while not copying upstream
  expression; reviewer diff-checks similarity + behavior fixtures stay green.
- M1b thresholds/semantics are audit-specified (§7.1); guard changes risk
  false refusals — tests must cover stale/missing snapshot fail directions
  per lane class (flagship vs cheap).
- License: AGPL text must be verbatim FSF text (no edits); COMMERCIAL.md
  carries no pricing/terms (owner-deferred); v0.1.0 artifacts untouched.
- Pre-existing dirty INDEX stash (`pre-epic dirty INDEX revert`) stays
  stashed until owner directs restore/drop.

## Extension: glm5.4 audit P0 trust core (2026-12-27)

Source: `IDEAS/raw/2026-12-27-glm5.4-super-agent-brain_audit_agent_brief.md`
§4.1 (8 items; closes C1/C2/C3 + E1–E4 + S1/S3/S6/S7/S8 + PF2 + M2). Indexed as
IDEA-054…061. Order follows the brief (1+6 one PR; 2 largest; 3+8 cheap
silent-failure stops pulled early). Concerns route to the Qwen session
per owner rule, not to the owner.

| # | Step | Size | INDEX |
|---|---|---|---|
| G1 | P0-1+P0-6: outcome-bound merge gate (green CI roll-up + reviewed head, review-row outcome ok bound to head SHA, pr-merge/auto-merger share one lib + one GitHub call) + single model-family taxonomy lib (footer stamped from ledger row's executed model) | L | 054, 059 |
| G2 | P0-3: fail-closed git checks (all gates) + dirty finish stashed/ledgered/ticketed, repo left dispatchable | S/M | 056 |
| G3 | P0-8: https required for non-loopback runner URLs (explicit opt-in env only) | S | 061 |
| G4 | P0-5: token-scope check in doctor + pre-dispatch; GitHub ruleset bootstrap (init offers) | M | 058 |
| G5 | P0-7: owner-confirmation verified via comment/issue reference (free-text refused); risk scan wired into remote path | M | 060 |
| G6 | P0-4: remote session interrupt on timeout/abort; machine-readable final line (prose reply = recorded error, transcript saved) | M | 057 |
| G7 | P0-2: scripted stage/commit/push in wrapper (model never asked to commit); gitleaks scan of range before push, planted-key fixture blocks | L | 055 |
| F2 | Final: VERSION 0.2.0→0.3.0, CHANGELOG `[Unreleased]`→`[0.3.0]` promote, fresh epic→main PR (owner merges + tags) | S | — |

Acceptance per brief §4.1 verbatim (each step's PR proves its acceptance
test: red-CI/outcome-less review refused; planted key blocks push; non-repo
dir refused by all three gates + dirty run leaves repo dispatchable;
timed-out fixture receives interrupt + prose-as-error; doctor fails
admin/org-scoped token; fallback reviewer certified vs executed model +
deleting the duplicated family functions keeps tests green;
free-text confirmation refused + remote HIGH classified; non-loopback
http refused without opt-in).

## Extension 2: Batch A small wins (2026-12-28)

Owner directive: start with Batch A (small-effort wins woven from glm5.4 P1
+ older INDEX rows) before the P1 core. Same workflow: feature PRs into
`epic/audit-p0`, standing reviewer (ponytail-review format) per step,
final PR left for owner merge.

| # | Step | Size | INDEX |
|---|---|---|---|
| A1 | P1-2 fail-closed redaction (digest produces nothing on redactor failure; verdict-note likewise) + session storage moved under 0600 state dir and transcripts redacted at rest | S | 063 |
| A2 | P1-8 residue lint in offline suite: fails on internal hostnames, hard-coded `/usr/local/bin/dsh`, passwordless-sudo supervisor calls, and placeholder leftovers; replace sudo supervisor calls with a config-held service command; doctor refuses workspace with placeholders | S | 067 |
| A3 | State-dir self-audit U14 (orphan locks, stale queue rows, unknown dispatch lanes; zero-token) as CHECKS row default-disabled + checker script/test | S | 007 |
| A4 | Runtime-facts block injected at dispatch (queue depth/age, quota snapshot, endpoints, lane models) into brief context; queue depth+age digest facts (IDEA-008) only if naturally same block, else separate follow-up | S | 038 (+008?) |
| F3 | Final: VERSION 0.3.0→0.4.0, CHANGELOG fresh `[Unreleased]` (A1-A4 + B1-B8 entries)→`[0.4.0]` promote, fresh epic→main PR (owner merges + tags) | S | — |

Deferred after Batch A (P1 core, separate decision): P1-1 hooks, P1-3
env-as-data, P1-4 scope matcher, P1-5 ledger rotation (after A3),
P1-6 runner split, P1-7 routing config, P1-9 per-repo verify, P1-11
python parity + failed-send exits, P1-12 concurrency cap. Skipped:
P1-10/IDEA-050 (owner-gated conflict, recorded), P1-13 (speculative).

## Extension 3: Batch B — glm5.4 P1 core minus P1-1 (2026-12-28)

Owner directive: proceed Batch B, skip P1-1 (in-harness hooks) for now.
Same workflow: feature PRs into `epic/audit-p0`, standing reviewer
(ponytail-review format) per step, concerns to Qwen session. F3 above
now executes after B8 (VERSION 0.4.0).

| # | Step | Size | INDEX |
|---|---|---|---|
| B1 | P1-3 env files parsed as data: NEW shared parser `scripts/env-lib.sh` (conf-lib has no load_env; stays untouched) replacing EVERY sourcing site (opencode-exec gh-agent.env, remote-opencode-exec opencode-runner.env, gh-agent.sh, token-scope-check.sh); `ticket_lib.py` hardened to same rules incl. folded `_read_notify_token`; command-substitution/backtick/bad lines rejected fail-closed (line+key only, never values); secret registry encrypted at rest via openssl whole-file `.enc` mode (keyfile `~/.config/<slug>/registry.key` 0600; explicit `encrypt` migration + `rekey`; doctor WARNs plaintext/missing-key; honest threat model: backup-exfil only, no MAC) | M | 064 |
| B2 | P1-4 single-pass scope matcher (one python process for whole file list; 3000-file cap retained fail-closed) | S/M | 065 |
| B3 | P1-12 remote concurrency cap + configurable local workers (default 1; ADR-009-compatible) | S/M | 069 |
| B4 | P1-11 ruff+pytest in offline suite/CI; failed sends exit nonzero + counted (ticket.py/tickets_remind.py) — both halves close on landing (IDEA-015 M7 + IDEA-068 E5; Start-next updated) | M | 015, 068 |
| B5 | P1-7 one routing configuration file; ROUTING.md table generated; drift check; hard-coded slugs removed from scripts | M | 014 |
| B6 | P1-6 remote runner split (API library + push flow + maintenance flow; test file split same seams) | L | 013 |
| B7 | P1-9 per-repository verify/release commands (workspace.conf-configured, consumed by preflight/release guards); IDEA-033 narrowed on landing to remaining setup/teardown hooks half (stays open) | M | 033 (narrow) |
| B8 | P1-5 ledger rotation + ticket index (size-based rotation; lane checks read index) | M | 066 |

Skipped this epic: P1-1 hooks (owner: for now), P1-10/IDEA-050 (owner-gated
conflict stands), P1-13 (speculative second seat).

Acceptance per brief §4.2 verbatim, incl.: B1 env substitution rejected;
B2 3,000-file PR classified by one interpreter start; B3 burst of queued
tasks runs at the configured limit (+ memory check per IDEA-069); B4 lint
and tests run in CI, failed reminder/resend ends nonzero with count line;
B6 no production script above 600 lines — exception noted at final
review: the remote files meet the 600 cap (`remote-api.sh` 525,
`remote-payload.sh` 449, `remote-push.sh` 454, `remote-maintenance.sh`
374, `remote-opencode-exec.sh` 287), but `opencode-exec.sh` (1089 lines,
tracked by IDEA-092) and `queue-pump.sh` (668 lines, tracked by
IDEA-093) remain above cap (`wc -l` at final review); B7 a Python repository passes
preflight and release guard with its own commands. F3 row above updates:
its `[Unreleased]` is created by A1-A4 + B1-B8 entries and promotes to
`[0.4.0]`.
