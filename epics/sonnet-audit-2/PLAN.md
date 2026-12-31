# Epic: sonnet-audit phase 2 — trust boundaries (v0.9.0)

Source: Sonnet 5.6 audit phase-2 items (IDEAS/INDEX IDEA-105 C2, IDEA-106
C3, IDEA-107 C4, IDEA-111 S1, IDEA-114 S4) + ADR-019 spike
(DECISIONS/ADR-019-executor-isolation.md). Stacked on epic/sonnet-audit
tip `421e4ee` (phase-1 PR #135 open, owner-merged separately; this epic's
final PR targets epic/sonnet-audit and retargets to main after #135 lands).

Roundtable 2026-12-31: builder + DeepSeek (standing) + Qwen thinking.
Owner decisions were put to the MiniMax proxy
(`nvidia/minimaxai/minimax-m3.1-flash`) per owner instruction — proxy
timed out 3x (both variants); decisions below therefore follow the
unanimous roundtable consensus + ADR-019 recommendation and are flagged
for owner review at the final PR (nothing merges without owner).

## Adjudicated decisions

- **S1 (IDEA-111): option A-minimal first** (ADR-019 phasing amended by
  roundtable ground truth: container has passwordless sudo + setpriv,
  NO docker/podman → B impossible here; C alone rejected as false
  assurance — agent reads the bot PAT and imitates anything the anchor
  trusts). Slice: dedicated unprivileged `sabo-exec` user; children drop
  via `sudo -n setpriv --reuid/--regid --clear-groups --no-new-privs`
  with `env -i` allowlist; ledgers/state stay owner-only 0700; repo
  worktrees shared-group writable; child runtime/session dirs outside
  the ledger tree (wrapper post-run readers keep group read); model keys
  only via owner-side localhost injecting proxy (per-run ephemeral
  token, real key never child-readable; opencode baseURL wiring is a
  build-verify gate — if v2.6.7 cannot override provider baseURL for the
  configured providers, STOP and report before drop-seam step).
  Egress firewall (per-user iptables owner-match, proxy+registry only)
  is its own later step, doctor-checked. Test seam: drop disabled only
  under ROLE_SCOPE_ALLOW_TESTS=1 (existing repo test-gate pattern).
  Option C (GitHub-anchored check) deferred to a follow-up after A.
- **S4 (IDEA-114): gate the full env-hook family** behind
  ROLE_SCOPE_ALLOW_TESTS=1 via one central gated resolver (internal
  assignments by scripts themselves are NOT env input and keep working):
  OWNER_CONFIRM_GH_BIN, GH_AGENT_BIN, GH_BIN, GH_AGENT,
  TOKEN_SCOPE_GH_BIN. GH_AGENT_ENV stays classified operator config
  (token-file location), not a test seam — residual documented, closed
  by S1-A env sanitization. Bot-identity check in owner_confirm_verified:
  verifying login (gh api user via resolved bin) must differ from
  OWNER_CONFIRM_USER, fail-closed on equal/unresolvable.
- **C2 (IDEA-105): ephemeral per-run review sessions** (both reviewers
  converged; Qwen switched from per-ticket). review/review-fallback:
  fresh XDG trio + fresh session id + fresh DB per run, no session
  marker, `--session-id` refused on review lanes; build lanes keep
  ADR-015 persistence. ADR-015 addendum in the C2 step.
  Proxy-decision note: adopted on unanimous roundtable, no proxy answer.
- **C3 (IDEA-106): count-header grammar** `SABO_FILES <n>` +
  `SABO_FILE <path>`×n before final SABO_RESULT line; validated at
  outcome-write (record_review_verdict) by exact set equality vs
  `git diff --name-status -z origin/$BASE...$head` (R/C destination,
  deletions included, sorted unique; BASE from recorded opencodeBase).
  Classes: files-missing / files-count / files-mismatch → unverified
  (ADR-016 vocabulary extends; no ledger schema change in this step).
  Old marker without block → malformed. Skills co-ship same step
  (ponytail-review SKILL, executor-dispatch SKILL, REVIEW.md).
- **C4 (IDEA-107): builder model from dispatch-log** latest build* row
  (ticket + resolved repo key + lane build/build-fallback), repo-key
  resolved via workspace.conf dir|remote rows + platform special-case;
  head join via dispatch-outcomes rc=0 row (ticket+repo+lane, after log
  ts) with head_sha == PR head; no-row/no-join → refuse, NO footer
  fallback for opencode builders; footer/log model disagreement →
  refuse. dsh path unchanged and checked first (documented footer-keyed
  exception). Interim trust label until S1-A lands.

## Steps

- **P2-1 S4 hooks + identity:** gated resolver at all live read sites +
  bot-identity check + ~35 test-fixture flag/stub migrations.
- **P2-2 C2 ephemeral review sessions** + ADR-015 addendum + as-run
  fresh-DB tests + `--session-id` refusal on review lanes.
- **P2-3 C3 structured verdict:** grammar + outcome-write validation +
  skills/REVIEW co-ship + legacy-marker tests.
- **P2-4 C4 dispatch-log builder:** resolver + selection + head join +
  footer-disagreement refusal + dsh exception docs/tests.
- **P2-5 S1-A proxy prototype:** build-verify opencode baseURL override;
  owner-side localhost injecting proxy (python stdlib, allowlisted
  provider hosts, per-run ephemeral token file in child-readable runtime
  dir only) + fixture proof a model-style request passes with dummy key.
  STOP-point: if baseURL override impossible for configured providers,
  report before proceeding.
- **P2-6 S1-A drop seam:** sabo-exec user provisioning (idempotent
  ensure script + doctor checks), setpriv drop in spawn arms, env -i
  allowlist, auth symlink removed for dropped child (proxy instead),
  child runtime dirs outside ledger tree, group-writable worktrees
  migration helper + doctor permission audit. Test-gate: ROLE_SCOPE_
  ALLOW_TESTS=1 disables drop (fixtures), production always drops.
- **P2-7 S1-A hostile fixture + egress:** A4-repro acceptance (child
  ledger write denied, key read denied, gh identity not owner, model
  call via proxy succeeds) as exec/pump suite cases; per-user egress
  firewall rules + doctor check (fail-closed dispatch when enabled but
  unprovisioned).
- **F1 Promotion:** VERSION 0.9.0 + CHANGELOG [0.9.0] (breaking) +
  PRODUCT; phase-2 IDEA rows (105/106/107/111/114) deleted w/ closures;
  ADR-019 status update (A landed / C deferred); GLM whole-epic final
  review; stacked PR → epic/sonnet-audit left for owner.

## Deferred

S1 option C anchor (after A), B/D, S5, P1–P3, M1–M4, U2–U6 (parked rows
unchanged). C4 col13 head_sha ledger column (follow-up IDEA if needed).

Status: P2-1..P2-7 landed (PRs #136 hooks+identity, #137 ephemeral review, #138 SABO_FILES verdict, #139 builder-model log, #140 proxy, #141 provisioning, #142 drop seam, #143 egress+hostile fixture), F1 promoted 0.9.0; GLM whole-epic final review pending at promotion; stacked PR to epic/sonnet-audit left for owner merge/tag.
