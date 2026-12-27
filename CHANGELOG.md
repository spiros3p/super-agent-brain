# Changelog

All notable changes to this repo recorded here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html) — rules in `docs/RELEASING.md`.

Pre-0.1.0 development is not recorded in this changelog; history before the versioning baseline lives in git log / PRs only.

## [Unreleased]

### Changed

- Merge gate (audit-p0 G1, P0-1 + P0-6): `scripts/pr-merge.sh` now requires a green CI `statusCheckRollup` and an `ok` review-outcome row bound to ticket + head SHA (`review-outcomes.tsv`, appended by `scripts/opencode-exec.sh` after a successful review-lane run); the stamped reviewer model comes from that row, and a disagreeing `--reviewer-model` refuses. One `dr_model_family` taxonomy in `scripts/dispatch-rules.sh` (sourced by `pr-merge.sh` + `check-pr-provenance.sh`); shared `scripts/pr-gate.sh` detail-fetch/rollup/outcome library also used by `auto-merge-deps.sh`.

## [0.2.0] - 2026-12-27

### Changed

- Light SABO rebrand: product short name SABO (Super Agent Brain Orchestrating Platform) in `README.md` header (title, social banner `ASSETS/sabo-social-image-preview-banner.jpeg`, release/license badges) and front-door docs; copyright holder is now SABO Contributors (`LICENSE`). Repository slug, CLI (`scripts/sabo`), workspace slug, and URLs/paths unchanged.
- License MITNC-1.0 → AGPL-3.0-only (dual: commercial license by separate agreement, `COMMERCIAL.md`; decision `DECISIONS/ADR-014-license-agpl-commercial.md`). v0.1.0 remains under MITNC-1.0.

## [0.1.0] - 2026-12-27

### Added

- Versioning baseline: `VERSION` file (`0.1.0`, promoted at first release), this changelog, `docs/RELEASING.md`, and `scripts/check-brain-version.sh` (+ offline test suite) gating `VERSION` ↔ changelog heading match.
- Trust docs: `CONTRIBUTING.md`, `SECURITY.md`, GitHub issue templates (`.github/ISSUE_TEMPLATE/bug_report.md`, `feature_request.md`), and `.github/PULL_REQUEST_TEMPLATE.md`.
- `DECISIONS/ADR-012-license-mitnc.md`: keep MITNC-1.0 for v0.1.0, revisit before any public/hosted launch.
- CI badge in `README.md` (offline-suite workflow).
- Provenance rows + `DECISIONS/ADR-013-dsh-superagent-lineage.md` lineage record (S2).
- `scripts/doctor.sh` operator readiness check + harness version pins in `workspace.conf` (S3).
- Verified-minimal profile in `ROUTING.md` + opt-in `ALLOW_NETWORK=1` endpoint probe in `scripts/check-model-routing.sh` (S4).
- Non-interactive `scripts/init.sh` + bootstrap upgrade path in `scripts/bootstrap.sh` (S5).
- Offline demo platform (`examples/demo-platform/`, `scripts/demo.sh`) proving loop mechanics with no network (S6).
- `scripts/sabo` CLI front door: `init|doctor|demo|version|help` (S7).
- Runner discovery/timeout/durations, strict-mode entry scripts, CI shellcheck + `bash -n` gates (S8).
- `README.md` front door + claim map, `docs/PRODUCT.md`, generated suite list (`scripts/generate-suite-list.sh`), `CLAUDE.md`/`CODEX.md` entrypoints, `ROUTING.md` verification (S9).
- Hostile runner fixtures + fail-closed permission/form gate in remote exec path (S10).
- Skills-drift check `scripts/check-skills-drift.sh` (CHECKS U15) + `.agents/skills/MANIFEST.sha256` (S11).
- Review-fix round: `init --non-interactive`, commented-form config preservation on rewrite, fail-closed review handoff, untruncated generated suite purposes, orphan-dir drift detection.
