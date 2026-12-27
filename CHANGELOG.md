# Changelog

All notable changes to this repo recorded here. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html) — rules in `docs/RELEASING.md`.

Pre-0.1.0 development is not recorded in this changelog; history before the versioning baseline lives in git log / PRs only.

## [0.1.0] - 2026-12-27

### Added

- Versioning baseline: `VERSION` file (`0.1.0`, promoted at first release), this changelog, `docs/RELEASING.md`, and `scripts/check-brain-version.sh` (+ offline test suite) gating `VERSION` ↔ changelog heading match.
- Trust docs: `CONTRIBUTING.md`, `SECURITY.md`, GitHub issue templates (`.github/ISSUE_TEMPLATE/bug_report.md`, `feature_request.md`), and `.github/PULL_REQUEST_TEMPLATE.md`.
- `DECISIONS/ADR-012-license-mitnc.md`: keep MITNC-1.0 for v0.1.0, revisit before any public/hosted launch.
- CI badge in `README.md` (offline-suite workflow).
