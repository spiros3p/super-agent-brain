# Contributing

## Branch

- Epic work: branch from `epic/productize`. Everything else: branch from `main`.
- One ticket per branch/PR. Brain changes land via reviewed PR only (`REVIEW.md`).

## Before opening a PR

```sh
bash scripts/run-tests.sh
shellcheck -S warning <changed scripts>
bash scripts/check-brain-version.sh   # if touching VERSION / CHANGELOG.md
```

All green, or the PR does not open.

## PR flow

1. Open PR with `.github/PULL_REQUEST_TEMPLATE.md` checklist completed.
2. External review must PASS before merge. Reviewer ≠ builder model family (ADR-005, `REVIEW.md` §Reviewer selection).
3. PR footer carries `## Agents & models` provenance (builder/reviewer seats + models); `pr-create.sh` generates it — never hand-forge.

## Docs style

Brain markdown in caveman voice: answer first, fluff gone, every technical fact kept (`.agents/skills/caveman/SKILL.md`). One fact, one home; elsewhere pointer only.
