#!/usr/bin/env bash
# Zero-token skills drift check (CHECKS.md U15): SKILL_SOURCES parity + row
# completeness + MANIFEST.sha256 hashes + orphan file/dir scan under .agents/skills/.
# Usage: check-skills-drift.sh [--root DIR] [--write-manifest]
#   --root DIR         Repository root (default: parent of this script's dir;
#                      CHECK_SKILLS_DRIFT_ROOT env overrides the default).
#   --write-manifest   (Re)generate .agents/skills/MANIFEST.sha256 from the
#                      current tree (sorted, deterministic), print the entry
#                      count, exit 0. Drift checks are skipped in this mode.
# Exit: 0 clean, 1 drift found, 2 usage/io error (fail-closed).
# Pure bash + coreutils (sha256sum, find, sort); no network, no jq.
set -euo pipefail

fail_usage() { echo "check-skills-drift: FAIL: $*" >&2; exit 2; }

ROOT="${CHECK_SKILLS_DRIFT_ROOT:-}"
WRITE_MANIFEST=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root)
      [ "$#" -ge 2 ] || fail_usage "--root needs a value"
      ROOT="$2"; shift 2 ;;
    --write-manifest)
      WRITE_MANIFEST=1; shift ;;
    -h|--help)
      echo "Usage: check-skills-drift.sh [--root DIR] [--write-manifest]"
      echo "Exit: 0 clean, 1 drift, 2 usage/io error (fail-closed)."
      exit 0 ;;
    *)
      fail_usage "unknown argument: $1 (expected --root DIR | --write-manifest)" ;;
  esac
done

if [ -z "$ROOT" ]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
[ -d "$ROOT" ] || fail_usage "root is not a directory: $ROOT"
[ -r "$ROOT" ] || fail_usage "root not readable: $ROOT"
command -v sha256sum >/dev/null 2>&1 || fail_usage "sha256sum not found (coreutils required)"

SKILLS_DIR="$ROOT/.agents/skills"
SOURCES="$ROOT/.agents/SKILL_SOURCES.md"
MANIFEST="$SKILLS_DIR/MANIFEST.sha256"
[ -d "$SKILLS_DIR" ] || fail_usage "no skills directory: $SKILLS_DIR"
[ -r "$SKILLS_DIR" ] || fail_usage "skills directory not readable: $SKILLS_DIR"

trim_cell() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Cell text with surrounding whitespace and one pair of backticks stripped.
cell_text() {
  local s
  s="$(trim_cell "$1")"
  s="${s#\`}"
  s="${s%\`}"
  trim_cell "$s"
}

# Empty for drift purposes: blank, '-', or em-dash placeholder.
is_empty_cell() {
  local s
  s="$(cell_text "$1")"
  case "$s" in
    ''|'-'|'—') return 0 ;;
    *) return 1 ;;
  esac
}

lower_text() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# Skill dirs: immediate children of .agents/skills/ containing SKILL.md.
skill_names=()
shopt -s nullglob
for d in "$SKILLS_DIR"/*/; do
  [ -f "$d/SKILL.md" ] || continue
  skill_names+=("$(basename "$d")")
done
shopt -u nullglob
if [ "${#skill_names[@]}" -gt 0 ]; then
  sorted_names="$(printf '%s\n' "${skill_names[@]}" | LC_ALL=C sort)"
  skill_names=()
  while IFS= read -r n; do skill_names+=("$n"); done <<< "$sorted_names"
fi

# --write-manifest: regenerate from the current tree, then exit 0.
if [ "$WRITE_MANIFEST" -eq 1 ]; then
  [ "${#skill_names[@]}" -gt 0 ] || fail_usage "no skills (dirs with SKILL.md) under $SKILLS_DIR; refusing to write empty manifest"
  tmp_manifest="$(mktemp "$SKILLS_DIR/.MANIFEST.sha256.tmp.XXXXXX")"
  trap 'rm -f "$tmp_manifest"' EXIT
  for n in "${skill_names[@]}"; do
    hash="$(sha256sum "$SKILLS_DIR/$n/SKILL.md" | awk '{print $1}')"
    printf '%s  %s/SKILL.md\n' "$hash" "$n" >>"$tmp_manifest"
  done
  mv "$tmp_manifest" "$MANIFEST"
  trap - EXIT
  echo "check-skills-drift: wrote ${#skill_names[@]} entries to $MANIFEST"
  exit 0
fi

# Default mode needs the provenance table; unreadable/missing is io fail-closed.
[ -f "$SOURCES" ] || fail_usage "no such file: $SOURCES"
[ -r "$SOURCES" ] || fail_usage "not readable: $SOURCES"

FAILURES=0
warn_msg() { echo "check-skills-drift: WARN: $*"; }
fail_msg() { echo "check-skills-drift: FAIL: $*" >&2; FAILURES=$((FAILURES + 1)); }

declare -A SKILL_SET=()
for n in "${skill_names[@]}"; do SKILL_SET["$n"]=1; done

# Parse SKILL_SOURCES.md data rows: second cell is the local path
# '.agents/skills/<name>'; columns: 1 Skill, 2 Local path, 3 Upstream URL,
# 4 Upstream path, 5 Pulled commit, 6 License, 7 Adaptation.
declare -A ROW_UPSTREAM=() ROW_PULLED=() ROW_LICENSE=()
row_names=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    '|'*) ;;
    *) continue ;;
  esac
  IFS='|' read -r -a cells <<< "$line"
  [ "${#cells[@]}" -ge 4 ] || continue
  localpath="$(cell_text "${cells[2]:-}")"
  case "$localpath" in
    '.agents/skills/'*) ;;
    *) continue ;;
  esac
  name="${localpath#.agents/skills/}"
  name="${name%/}"
  case "$name" in
    ''|*/*) continue ;;
  esac
  if [ -n "${ROW_UPSTREAM[$name]+x}" ]; then
    fail_msg "duplicate SKILL_SOURCES.md row for skill: $name"
    continue
  fi
  ROW_UPSTREAM["$name"]="${cells[3]:-}"
  ROW_PULLED["$name"]="${cells[5]:-}"
  ROW_LICENSE["$name"]="${cells[6]:-}"
  row_names+=("$name")
done <"$SOURCES"

# a. Parity: every skill dir has a row; every row has a skill dir.
for n in "${skill_names[@]}"; do
  [ -n "${ROW_UPSTREAM[$n]+x}" ] || fail_msg "skill dir without SKILL_SOURCES.md row: .agents/skills/$n"
done
for n in "${row_names[@]}"; do
  [ -n "${SKILL_SET[$n]+x}" ] || fail_msg "SKILL_SOURCES.md row without skill dir: .agents/skills/$n"
done

# b. Row completeness. Local rows (Upstream URL cell exactly 'local',
# case-insensitive) are exempt from upstream/pull-commit fields; every
# row needs a license cell, and an 'unverified' license passes with a WARN.
for n in "${row_names[@]}"; do
  upstream="$(cell_text "${ROW_UPSTREAM[$n]}")"
  pulled="${ROW_PULLED[$n]}"
  license="${ROW_LICENSE[$n]}"
  case "$(lower_text "$upstream")" in
    local) ;;
    *)
      if is_empty_cell "$upstream"; then
        fail_msg "row $n: empty Upstream URL cell"
      fi
      if is_empty_cell "$pulled"; then
        fail_msg "row $n: empty Pulled commit cell"
      fi
      ;;
  esac
  if is_empty_cell "$license"; then
    fail_msg "row $n: empty License cell"
  else
    case "$(lower_text "$license")" in
      *unverified*) warn_msg "skill $n: license unverified (row completeness passes)" ;;
    esac
  fi
done

# c. Manifest hashes: must exist, match every SKILL.md, no extra/missing
# entries, sorted '<sha256>  <skill-name>/SKILL.md' lines.
if [ ! -f "$MANIFEST" ]; then
  fail_msg "missing manifest: $MANIFEST (run: check-skills-drift.sh --write-manifest)"
else
  declare -A MANIFEST_HASH=()
  manifest_names=()
  while IFS= read -r mline || [ -n "$mline" ]; do
    [ -n "$mline" ] || continue
    if [[ "$mline" =~ ^([0-9a-f]{64})[[:space:]][[:space:]]([^/]+)/SKILL\.md$ ]]; then
      mname="${BASH_REMATCH[2]}"
      if [ -n "${MANIFEST_HASH[$mname]+x}" ]; then
        fail_msg "duplicate manifest entry for skill: $mname"
        continue
      fi
      MANIFEST_HASH["$mname"]="${BASH_REMATCH[1]}"
      manifest_names+=("$mname")
    else
      fail_msg "malformed manifest line (want '<sha256>  <skill>/SKILL.md'): $mline"
    fi
  done <"$MANIFEST"
  if [ "${#manifest_names[@]}" -gt 0 ]; then
    sorted_manifest="$(printf '%s\n' "${manifest_names[@]}" | LC_ALL=C sort)"
    actual_manifest="$(printf '%s\n' "${manifest_names[@]}")"
    [ "$sorted_manifest" = "$actual_manifest" ] || fail_msg "manifest entries not sorted by skill name: $MANIFEST"
  fi
  for n in "${skill_names[@]}"; do
    if [ -z "${MANIFEST_HASH[$n]+x}" ]; then
      fail_msg "manifest missing entry for skill: $n"
    else
      actual_hash="$(sha256sum "$SKILLS_DIR/$n/SKILL.md" | awk '{print $1}')"
      if [ "$actual_hash" != "${MANIFEST_HASH[$n]}" ]; then
        fail_msg "manifest hash mismatch for skill: $n (SKILL.md changed since manifest; run --write-manifest)"
      fi
    fi
  done
  for n in "${manifest_names[@]}"; do
    [ -n "${SKILL_SET[$n]+x}" ] || fail_msg "manifest extra entry for skill with no skill dir: $n"
  done
fi

# d. Orphan scan: regular files directly under .agents/skills/ other than
# the manifest itself (regression guard for the productivity-LICENSE orphan).
while IFS= read -r f; do
  base="$(basename "$f")"
  [ "$base" = "MANIFEST.sha256" ] && continue
  fail_msg "orphan file directly under .agents/skills/: $base"
done < <(find "$SKILLS_DIR" -maxdepth 1 -type f -print | LC_ALL=C sort)

# e. Orphan dirs: immediate child DIRECTORY (incl. hidden) without SKILL.md
# fails, naming it (would-have-caught class for a dropped/misnamed skill
# dir). Files at the root (the manifest) stay exempt - this scan is dirs
# only; a dir WITH SKILL.md is a skill (parity checks above judge it).
while IFS= read -r d; do
  [ -f "$d/SKILL.md" ] && continue
  fail_msg "orphan directory without SKILL.md directly under .agents/skills/: $(basename "$d")"
done < <(find "$SKILLS_DIR" -maxdepth 1 -type d ! -path "$SKILLS_DIR" -print | LC_ALL=C sort)

if [ "$FAILURES" -gt 0 ]; then
  echo "check-skills-drift: FAIL: $FAILURES drift finding(s) under $ROOT" >&2
  exit 1
fi
echo "check-skills-drift: PASS: ${#skill_names[@]} skills clean (parity, row completeness, manifest hashes, orphan file+dir scan) under $ROOT"
exit 0
