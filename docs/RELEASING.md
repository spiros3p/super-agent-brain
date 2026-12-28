# Releasing

> Brain-native release rules. `scripts/release-guard.sh` is child-repo oriented with an npm-oriented default path (`package.json` version checks) — NOT used for this brain repo; non-Node repos take the per-repo `RELEASE_CMD_<SLUG>` path (audit-p0 B7, `scripts/workspace.conf`) instead.

## Version source

- `VERSION` (repo root, plain `X.Y.Z`) = single version source. Nothing else carries the version.
- SemVer: breaking change → MAJOR bump; backward-compatible addition → MINOR; fix → PATCH. Pre-1.0: breaking change may land in a MINOR bump; major bumps reserved for 1.0.0+.
- Changelog headings in `CHANGELOG.md` follow [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## Gate

```sh
bash scripts/check-brain-version.sh   # VERSION format + changelog first heading = [Unreleased] or == VERSION
bash scripts/run-tests.sh             # full offline suite
shellcheck -S warning scripts/*.sh    # changed scripts at minimum
```

Any failure blocks release. No rc tags.

## Steps

1. Promote the existing `## [Unreleased]` heading itself in `CHANGELOG.md` to `## [X.Y.Z] - YYYY-MM-DD` as the top heading (top heading then equals `VERSION`); set `VERSION` to `X.Y.Z` if it differs. A fresh `[Unreleased]` section is created only AFTER release, for next-cycle work.
2. Run gate above — all green.
3. Owner merges epic PR (`epic/<epic-name>` for epic work, else `main`).
4. Owner creates annotated tag `vX.Y.Z` + GitHub Release from the promoted changelog section.
5. Fork template pin: forks stamp template commit SHA at init per `DECISIONS/ADR-011-website-roles-and-lifecycle.md` §Fork repo model — brain releases do not bump fork pins.
