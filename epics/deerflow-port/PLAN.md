# Epic A: port-guide P1 — brief & merge-evidence hardening (v0.7.0)

Source: `IDEAS/raw/2026-12-29-glm5.3-sabo-port-guide-consolidated.md` (grounded at v0.5.0;
several clauses already stale post-v0.6.0 — adjudicated below). Roundtable: builder +
DeepSeek (standing session) + Qwen (`nvidia/qwen/qwen4-35b-a3b#thinking`), 2026-12-29.
Deferred to later epics: P2 (red-proof ledger, narrow contracts), P3 (condensation +
mutation harness), P4 (skills discipline). IDEA-092 exec seam-split is NOT a prerequisite;
steps keep exec edits small.

## Adjudicated corrections to the guide

- 1.3 as-run evidence = session DB sqlite (`session_message.data.model` per message,
  verified live), sliced by run window for persistent sessions; fallback-lane model
  matching; remote clauses dead (family deleted).
- 1.2 splits: unverified rows (S1) before acceptance leaves; leaves only if redesigned
  (post-scripted-commit/pre-restore, tip-before plumbed) — default: drop leaves that
  duplicate pump critics / pr-merge scope authority, decide in S1 ADR.
- 1.5 approval (as landed, ADR-017): head = dispatch-dir HEAD at verify time;
  reference key = canonical API path of the approved object (comment vs issue
  are distinct keys); consume pre-spawn under flock (replay refuses).
- 1.1 trust text names wrapper-injected blocks (sync preamble/footer) as trusted orders;
  repo/third-party text fenced as data; validation pre-preamble; BRIEF_SHA256 unchanged.
- 2.2/3.x/4.x items deferred; P3.1 merges brief-format work with 1.1 learnings later.

## Steps (step branch + PR into epic; standing DeepSeek reviewer PASS before merge)

- S0 Intake: index the raw guide via `.agents/skills/ideas-intake/SKILL.md` (hash, gist,
  task rows IDEA-### for guide items with staleness notes; epic-A items open, P2/P3/P4
  rows deferred). INDEX-only change.
- S1 ADR + unverified verdicts: ADR-016 (merge-evidence semantics: `unverified` rows with
  `evidence_class` as 8th column, latest-wins revocation of prior `ok`, merge accepts
  approve only) + implementation (exec outcome block writes unverified rows on
  missing/malformed/mismatch/rc≠0 classes instead of no-row; run still fails;
  pr-gate latest-row semantics updated; REVIEW.md/tests). Acceptance leaves: only the
  `verify-cmd` leaf if ADR decides it survives (post-commit/pre-restore insertion,
  tip-before plumbed, opt-in) — else explicitly dropped in ADR.
- S2 Trust preamble + fences: `scripts/brief-fence.sh` (sha256 20-hex token design),
  wrapper trust block (single-source text artifact + verbatim test), pre-exec fence
  validation beside secret/risk scans (tampered/unclosed → refuse; no fences = fine).
  ORCHESTRATOR step-3 pointer updated.
- S3 As-run reviewer check: `scripts/check-review-model.sh` reading session DB via
  python3 sqlite3 stdlib, run-window slicing (exec records window epochs), sidecar
  `review-model-checks.tsv` (ts, ticket, repo, head_sha, configured, as_run, verdict);
  pr-merge stamps `<model>` / `<model> (unverified)`, mismatch refuses. Spike-gate:
  if served-model evidence proves unattainable in some path, default `unknown` (honest).
- S4 Delivery receipt: zero-token receipt builder (new script, e.g.
  `scripts/delivery-receipt.sh`) assembling ticket/verdict/model-verified-state/acceptance
  summary + `Not checked:` lines for absent evidence; writes
  `runs/<slug>__<ticket>/receipt.md`; `pr-notify.sh` consumes it when present.
  Vocabulary discipline (no verified/passed for absent evidence).
- S5 Approval redesign: ADR-017 (approval protocol: head binding, comment-id key,
  consume-on-successful-dispatch, flock approvals ledger) + implementation across
  owner-confirm/exec/guard/remote-less paths, breaking phrase change
  `SABO-APPROVE ticket=<t> brief-sha256=<hex> head=<40hex>`, replay refusal, docs/skills.
- F1 Promotion: VERSION 0.7.0 + CHANGELOG [0.7.0] + PRODUCT status; whole-epic final
  review; epic→main PR left unmerged for owner; tag/release by owner.

Status: S0–S5 + F1 landed on `epic/deerflow-port` (S1 ADR-016 unverified verdicts, S2 trust fences, S3 as-run reviewer check, S4 delivery receipt, S5/ADR-017 approval protocol; final-review fixes applied per step); F1 promoted 0.7.0. Epic→main PR pending owner merge/tag. IDEA-099–103 remain parked for Epics B/C.
