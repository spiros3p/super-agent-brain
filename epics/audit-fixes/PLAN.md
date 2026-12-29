# Epic: audit-fixes — post-v0.7.0 whole-repo audit follow-ups

Source: whole-repo ponytail audit 2026-12-29/30 (orchestrator session + Qwen
`nvidia/qwen/qwen4-35b-a3b#thinking`, consolidated; DeepSeek audit leg killed by
owner). No Must-fix findings. This epic lands Should-fix 1–4 + 6 from the
consolidated list. #5 (exec/pump seam splits) stays IDEA-092/093, briefed at
epic close, not built here.

Workflow: one step branch + PR per step into this epic, standing DeepSeek
reviewer Ship-gate (ponytail-review §4) before merge; final epic→main PR left
unmerged for owner merge/tag/release.

## Steps

- S1 Secret-material path refusal (`scripted-commit.sh`): before staging,
  refuse secret-shaped paths (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `*.p12`,
  `*.pfx`, `credentials*`, `secrets*`) with existing rc 21 no-commit
  semantics; content pattern scans unchanged; gitleaks stays optional
  second scanner. Closes the one fail-open leak path (unattended push of a
  secret whose content matches no pattern).
- S2 Ticket Python lifecycle (`ticket.py`/`ticket_lib.py`): status guards on
  reply/close (closed tickets never resurrect; close is idempotent — second
  close keeps first Closed stamp); `cmd_pr` action text generic ("merge per
  repo base branch", not hardcoded dev); `cmd_pr` dedupe made atomic
  (check+insert under one lock); delete dead `fail()`; rename `ATHENS` →
  `LOCAL_TZ`; fix autoclose docstring zone claim.
- S3 State-dir/slug consolidation: `record-verdict.sh` + `pr-notify.sh`
  source `role-scope.sh` and call `role_state_dir` (drop inline copies);
  `state-audit.sh` sources `queue-lib.sh` for `queue_slug`;
  `delivery-receipt.sh` stays standalone (bash/awk-only contract) with
  comment pointing at canonical rule. Governor's separate
  `GOVERNOR_ALLOW_TESTS` flag documented as deliberate second policy, not
  merged.
- S4 Doc micro-fixes: HIGH-risk refusal message names the approved object
  correctly for both ref forms (comment vs issue body/title);
  REVIEW.md `Scope:` line wording matches enforcement (anchored line
  anywhere, not necessarily first).
- F1 Promotion: VERSION 0.7.1 + CHANGELOG [0.7.1] + PRODUCT status;
  whole-epic final review; epic→main PR left unmerged for owner.

## Deferred (recorded, not built)

- #5 IDEA-092 `opencode-exec.sh` seam split ≤600 lines (now 1582 lines);
  IDEA-093 `queue-pump.sh` seam split ≤600 lines (now 638 lines). Brief at
  epic close.
- Nice-to-haves from audit: latest-sidecar awk dedupe, `mktemp` TMPDIR
  consistency, run-tests parallelization, ledger rotation for outcome
  ledgers, `[FILL: platform name]` in AGENTS.md, `gsc.sh` exit-path tests.

Status: S1–S4 landed (PRs #110 secret-paths, #111 ticket-py, #112 state-dir consolidation, #113 doc wording), F1 promoted 0.7.1; epic-to-main PR pending owner merge/tag; IDEA-092/093 (exec/pump seam splits) remain open, briefed at epic close.
