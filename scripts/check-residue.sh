#!/usr/bin/env bash
# Zero-token workspace residue lint (audit-p0 A2, IDEA-067/P1-8): fail when
# production files carry host-local residue that must live in env/config.
# Usage: check-residue.sh [--root DIR]   (CHECK_RESIDUE_ROOT env overrides default)
# Exit: 0 clean, 1 findings, 2 usage/io error (fail-closed; empty scan = 2).
# Scope (tracked files only, via git ls-files at root):
#   scripts/*.sh (non-test), scripts/workspace.conf, root *.md, docs/*.md,
#   RUNBOOKS/*.md, .agents/tools/*.md, .agents/skills/*/SKILL.md
# Excluded: templates/ (fork templates), IDEAS/raw/ (source evidence),
#   tests (*.test.sh, test-*.sh, scripts/tests/, *.fixtures/), CHANGELOG.md
#   (path allowlist by exclusion: historical release record; its contents
#   describe past states and are never shipped config or instructions).
# Rules (pattern literals are built in code, never written contiguously in
# this file, so this checker does not flag itself):
#   R1 internal-host: docker-internal search host:port literal, or a
#      tailscale-suffix (*.ts.net) hostname.
#   R2 hard-coded-dsh-path: fixed system-bin absolute path to the dsh binary.
#   R3 passwordless-privilege-escalation: the privileged supervisorctl
#      invocation literal (built in code); refer by this rule name only,
#      never quote the literal in code comments or reports.
#   R4 placeholder: bracketed FILL marker awaiting template fill-in.
# Allowlist (exact, with reason):
#   - R4, AGENTS.md, the platform-name fill line: template line every clone
#     replaces with its platform name during SETUP (AGENTS.md header); the
#     template repo itself cannot carry a filled name, and doctor.sh's
#     placeholders check refuses instantiated workspaces that leave it.
#     No other AGENTS.md fill line is allowlisted.
#   - R4, INIT.md, the Children fill line: human-owned template; owner
#     fills (INIT.md is human-owned, never agent-rewritten; doctor.sh
#     excludes INIT.md from its placeholders scan entirely). No other
#     INIT.md fill line is allowlisted.
# R4 stays FILL-only: '(populate during SETUP.md:' guidance lines are
# lint-clean template state (doctor.sh placeholders counts them as
# unfilled in instantiated workspaces; R4 does not).
set -euo pipefail

fail_usage() { echo "check-residue: FAIL: $*" >&2; exit 2; }

ROOT="${CHECK_RESIDUE_ROOT:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root)
      [ "$#" -ge 2 ] || fail_usage "--root needs a value"
      ROOT="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: check-residue.sh [--root DIR]"
      echo "Exit: 0 clean, 1 findings, 2 usage/io error (fail-closed)."
      exit 0 ;;
    *)
      fail_usage "unknown argument: $1 (expected --root DIR)" ;;
  esac
done

if [ -z "$ROOT" ]; then
  ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fi
[ -d "$ROOT" ] || fail_usage "root is not a directory: $ROOT"
[ -r "$ROOT" ] || fail_usage "root not readable: $ROOT"
command -v git >/dev/null 2>&1 || fail_usage "git not found (tracked-file scan requires git)"

# Rule patterns, built from pieces so no literal appears in this file.
PAT_R1_HOST='searxng'":8080"
PAT_R1_TS='[A-Za-z0-9.-]+[.](ts)[.]net'
PAT_R2='/usr/local/bin/'"dsh"
PAT_R3='sudo -n super'"visorctl"
PAT_R4='['"FILL"
ALLOW_R4_LINE='You platform orchestrator for **['"FILL: platform name]**. Brain = markdown. Seats/models: \`ROUTING.md\` §Seats (Harnesses); configure during \`SETUP.md\`, swap anytime."
ALLOW_INIT_LINE='Children: ['"FILL: populated during \`SETUP.md\` from \`SERVICES.md\` and \`scripts/workspace.conf\`]."

tracked=""
if ! tracked="$(git -C "$ROOT" ls-files 2>/dev/null)"; then
  fail_usage "git ls-files failed at $ROOT (not a git work tree?)"
fi
[ -n "$tracked" ] || fail_usage "empty scan: no tracked files at $ROOT"

findings=0
scanned=0
hit_files=""
lineno=0

report() { # <rule-name> <path> <lineno>
  findings=$((findings + 1))
  hit_files="$hit_files $2"
  printf 'FAIL %s %s:%s\n' "$1" "$2" "$3"
}

while IFS= read -r f; do
  [ -n "$f" ] || continue
  # Path allowlist / exclusions (outside production scope).
  case "$f" in
    CHANGELOG.md) continue ;; # historical record (see header)
    templates/*|IDEAS/raw/*) continue ;;
    *.test.sh|test-*.sh|scripts/test-*.sh|scripts/tests/*) continue ;;
    *.fixtures|*.fixtures/*) continue ;;
  esac
  # Production scope only.
  case "$f" in
    scripts/*.sh) ;;
    scripts/workspace.conf) ;;
    docs/*.md) ;;
    RUNBOOKS/*.md) ;;
    .agents/tools/*.md) ;;
    .agents/skills/*/SKILL.md) ;;
    *.md)
      case "$f" in
        */*) continue ;; # root *.md only; docs/*.md handled above
      esac
      ;;
    *) continue ;;
  esac
  [ -r "$ROOT/$f" ] || continue
  scanned=$((scanned + 1))

  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    case "$line" in
      *"$PAT_R1_HOST"*) report "R1-internal-host" "$f" "$lineno" ;;
    esac
    if printf '%s' "$line" | grep -Eq -- "$PAT_R1_TS"; then
      report "R1-internal-host" "$f" "$lineno"
    fi
    case "$line" in
      *"$PAT_R2"*) report "R2-hard-coded-dsh-path" "$f" "$lineno" ;;
    esac
    case "$line" in
      *"$PAT_R3"*) report "R3-passwordless-privilege-escalation" "$f" "$lineno" ;;
    esac
    case "$line" in
      *"$PAT_R4"*)
        # Allowlisted exact template lines (see header): AGENTS.md, INIT.md.
        # Exact-line equality after stripping surrounding whitespace: a
        # same-line extra marker or any other extra text fails.
        stripped="${line#"${line%%[![:space:]]*}"}"
        stripped="${stripped%"${stripped##*[![:space:]]}"}"
        case "$f" in
          AGENTS.md)
            [ "$stripped" = "$ALLOW_R4_LINE" ] || report "R4-placeholder" "$f" "$lineno"
            ;;
          INIT.md)
            [ "$stripped" = "$ALLOW_INIT_LINE" ] || report "R4-placeholder" "$f" "$lineno"
            ;;
          *) report "R4-placeholder" "$f" "$lineno" ;;
        esac
        ;;
    esac
  done <"$ROOT/$f"
  lineno=0
done <<EOF
$tracked
EOF

[ "$scanned" -gt 0 ] || fail_usage "empty scan: no in-scope tracked files at $ROOT"

if [ "$findings" -gt 0 ]; then
  nfiles="$(printf '%s' "$hit_files" | tr ' ' '\n' | grep -v '^$' | sort -u | wc -l | tr -d ' ')"
  echo "check-residue: $findings finding(s) in $nfiles file(s); $scanned file(s) scanned" >&2
  exit 1
fi
echo "check-residue: OK ($scanned tracked production file(s) scanned, 0 findings)"
exit 0
