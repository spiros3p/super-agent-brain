#!/usr/bin/env bash
# Brain-native version gate: VERSION file vs CHANGELOG.md first version heading.
# Usage: check-brain-version.sh [--version-file F] [--changelog F]
#   Defaults: <repo-root>/VERSION and <repo-root>/CHANGELOG.md.
#   Whole VERSION file must be exactly one line matching
#     ^[0-9]+\.[0-9]+\.[0-9]+$ (a single trailing newline is allowed;
#     embedded newlines/extra blank lines fail).
#   CHANGELOG first version heading ([X.Y.Z] / [Unreleased]) must be exactly
#     the VERSION value, or [Unreleased] when no release heading exists yet.
# Exit: 0 match, 1 mismatch, 2 usage/io error (fail-closed).
set -euo pipefail

fail_usage() { echo "check-brain-version: FAIL: $*" >&2; exit 2; }

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="$ROOT/VERSION"
CHANGELOG_FILE="$ROOT/CHANGELOG.md"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version-file)
      [ "$#" -ge 2 ] || fail_usage "--version-file needs a value"
      VERSION_FILE="$2"; shift 2 ;;
    --changelog)
      [ "$#" -ge 2 ] || fail_usage "--changelog needs a value"
      CHANGELOG_FILE="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: check-brain-version.sh [--version-file F] [--changelog F]"
      echo "Exit: 0 match, 1 mismatch, 2 usage/io error (fail-closed)."
      exit 0 ;;
    *)
      fail_usage "unknown argument: $1 (expected --version-file F | --changelog F)" ;;
  esac
done

[ -f "$VERSION_FILE" ] || fail_usage "no such version file: $VERSION_FILE"
[ -r "$VERSION_FILE" ] || fail_usage "version file not readable: $VERSION_FILE"
[ -f "$CHANGELOG_FILE" ] || fail_usage "no such changelog: $CHANGELOG_FILE"
[ -r "$CHANGELOG_FILE" ] || fail_usage "changelog not readable: $CHANGELOG_FILE"

# Sentinel 'x' preserves trailing newlines that $(...) would strip, so we
# can strip exactly one trailing newline and reject any remaining newline
# (multi-line content or extra blank line) instead of line-oriented grep.
RAW_VERSION="$({ cat "$VERSION_FILE" || exit 1; printf 'x'; })" || fail_usage "cannot read version file: $VERSION_FILE"
RAW_VERSION="${RAW_VERSION%x}"
case "$RAW_VERSION" in
  *$'\n') RAW_VERSION="${RAW_VERSION:0:${#RAW_VERSION}-1}" ;;
esac
VERSION="$RAW_VERSION"
case "$VERSION" in
  *$'\n'*)
    echo "check-brain-version: FAIL: VERSION file must contain exactly one line ($VERSION_FILE)" >&2
    exit 1 ;;
esac
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "check-brain-version: FAIL: VERSION '$VERSION' does not match ^[0-9]+\\.[0-9]+\\.[0-9]+\$ ($VERSION_FILE)" >&2
  exit 1
fi

HEADING="$(grep -m1 -E '^## \[[^]]+\]' "$CHANGELOG_FILE" | sed -E 's/^## \[([^]]+)\].*$/\1/')" || true
if [ -z "$HEADING" ]; then
  echo "check-brain-version: FAIL: no version heading (## [X.Y.Z] or ## [Unreleased]) in $CHANGELOG_FILE" >&2
  exit 1
fi

if [ "$HEADING" = "Unreleased" ] || [ "$HEADING" = "$VERSION" ]; then
  echo "check-brain-version: PASS: VERSION $VERSION matches changelog heading [$HEADING]"
  exit 0
fi

echo "check-brain-version: FAIL: changelog first heading [$HEADING] != VERSION $VERSION and != [Unreleased] ($CHANGELOG_FILE)" >&2
exit 1
