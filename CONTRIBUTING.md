# Contributing

## Branch

- Branch from `main` (or the active epic branch when an epic is in flight).
- One ticket per branch/PR. Brain changes land via reviewed PR only (`REVIEW.md`).

## Before opening a PR

```sh
bash scripts/run-tests.sh
shellcheck -S warning <changed scripts>
bash scripts/check-brain-version.sh   # if touching VERSION / CHANGELOG.md
```

All green, or the PR does not open.

## License terms for contributions

Inbound = outbound: contributions submitted to this project are licensed under AGPL-3.0-only (`LICENSE`), and the project may license the same contributions under alternative or commercial terms. No CLA signature needed — submitting a PR means you agree to these terms.

## PR flow

1. Open PR with `.github/PULL_REQUEST_TEMPLATE.md` checklist completed.
2. External review must PASS before merge. Reviewer ≠ builder model family (ADR-005, `REVIEW.md` §Reviewer selection).
3. PR footer carries `## Agents & models` provenance (builder/reviewer seats + models); `pr-create.sh` generates it — never hand-forge.

## Docs style

Brain markdown in caveman voice: answer first, fluff gone, every technical fact kept (`.agents/skills/caveman/SKILL.md`). One fact, one home; elsewhere pointer only.
