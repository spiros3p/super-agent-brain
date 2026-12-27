#!/usr/bin/env bash
# scripted-commit.sh - sourced library: wrapper-side stage/scan/commit/push.
#
# scripted_commit_push <dir> <expected-branch> <ticket> <commit-message>
#
# The model never stages, commits, or pushes (audit-p0 G7 / P0-2, S1/S8):
# the calling wrapper runs this helper post-session in its ticket-branch
# checkout. Stages with `git add -A`, runs the credential gate BEFORE any
# commit, commits with the caller message, then pushes `origin <branch>`
# (never force).
#
# Credential gate, two scanners in order:
#   1. sibling check-brief-secrets.sh fed the staged diff on stdin
#      (missing or nonzero -> blocked; scanner error fails closed too).
#   2. gitleaks binary ONLY if on PATH: version-defensive invocation
#      (`detect --source <staged-diff-tempfile>`, `--no-git`/`--redact`
#      included only when the installed version's help advertises them);
#      absent gitleaks is logged and skipped (scanner 1 still runs).
# Which scanner(s) ran is logged to stderr. On a block the helper unstages
# (`git reset` mixed), restoring the worktree-dirty state; no commit is
# created and no credential value is ever printed by this helper.
#
# Stdout: ONLY the commit sha on success (0), and on push failure (23,
# where the local commit exists). All diagnostics go to stderr.
#
# Return codes:
#   0  pushed
#   10 no changes (porcelain empty; nothing staged)
#   21 credential-blocked (unstaged restored, no commit)
#   22 wrong branch (not <expected-branch>, or main/dev/production)
#   23 push failed (local commit exists; sha printed, loud stderr)
#   24 other failure (bad args, not a git checkout, commit failure;
#      commit failure unstages back to worktree-dirty)

SCRIPTED_COMMIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

scripted_commit_message_of() { # <lane> <ticket>
  printf '%s(%s): sabo dispatch' "${1:-}" "${2:-}"
}

scripted_commit_push() {
  local dir="${1:-}" expected="${2:-}" ticket="${3:-}" msg="${4:-}"
  local cur="" porcelain="" checker="" scan_rc=0 gl=""
  if [ -z "$dir" ] || [ -z "$expected" ] || [ -z "$msg" ]; then
    echo "scripted-commit: usage: scripted_commit_push <dir> <expected-branch> <ticket> <commit-message>" >&2
    return 24
  fi
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
    echo "scripted-commit: FAIL: not a git checkout: $dir (ticket ${ticket:-?})" >&2
    return 24
  }
  cur="$(git -C "$dir" branch --show-current 2>/dev/null || true)"
  case "$cur" in
    main|dev|production)
      echo "scripted-commit: FAIL: refusing on protected branch '$cur' (expected '$expected', ticket ${ticket:-?})" >&2
      return 22 ;;
  esac
  if [ "$cur" != "$expected" ]; then
    echo "scripted-commit: FAIL: wrong branch '${cur:-detached HEAD}' (expected '$expected', ticket ${ticket:-?})" >&2
    return 22
  fi
  porcelain="$(git -C "$dir" status --porcelain 2>/dev/null || true)"
  if [ -z "$porcelain" ]; then
    echo "scripted-commit: no changes in $dir on $expected; nothing staged (ticket ${ticket:-?})" >&2
    return 10
  fi
  if ! git -C "$dir" add -A >/dev/null 2>&1; then
    echo "scripted-commit: FAIL: git add -A failed in $dir (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 24
  fi
  local staged=""
  staged="$(git -C "$dir" diff --cached --text 2>/dev/null || true)"
  # Scanner 1: sibling check-brief-secrets.sh on the staged diff (stdin).
  checker="$SCRIPTED_COMMIT_DIR/check-brief-secrets.sh"
  echo "scripted-commit: credential scan 1/2: check-brief-secrets.sh (staged diff)" >&2
  if [ -f "$checker" ]; then
    scan_rc=0
    printf '%s\n' "$staged" | bash "$checker" >/dev/null || scan_rc=$?
  else
    scan_rc=2
    echo "scripted-commit: FAIL: missing sibling credential checker: $checker" >&2
  fi
  if [ "$scan_rc" -ne 0 ]; then
    echo "scripted-commit: BLOCKED credential scan (check-brief-secrets.sh exit $scan_rc) in $dir on $expected; unstaging, no commit (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 21
  fi
  # Scanner 2: gitleaks only if on PATH (absent path: logged, skipped).
  gl="$(command -v gitleaks 2>/dev/null || true)"
  if [ -n "$gl" ]; then
    local gl_help="" gl_flags="" tmpf=""
    gl_help="$("$gl" detect --help 2>&1 || true)"
    case "$gl_help" in *"--no-git"*) gl_flags="$gl_flags --no-git" ;; esac
    case "$gl_help" in *"--redact"*) gl_flags="$gl_flags --redact" ;; esac
    echo "scripted-commit: credential scan 2/2: gitleaks ($gl detect --source <staged-diff>$gl_flags; version-defensive)" >&2
    tmpf="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-staged.XXXXXX" 2>/dev/null || true)"
    if [ -z "$tmpf" ] || [ ! -f "$tmpf" ]; then
      echo "scripted-commit: BLOCKED gitleaks scan (cannot create staged-diff temp file); unstaging, no commit" >&2
      git -C "$dir" reset -q >/dev/null 2>&1 || true
      return 21
    fi
    printf '%s\n' "$staged" >"$tmpf"
    scan_rc=0
    # Intentional word-split: gl_flags is a fixed flag list built above.
    # shellcheck disable=SC2086
    "$gl" detect --source "$tmpf" $gl_flags >/dev/null 2>&1 || scan_rc=$?
    rm -f "$tmpf"
    if [ "$scan_rc" -ne 0 ]; then
      echo "scripted-commit: BLOCKED credential scan (gitleaks exit $scan_rc) in $dir on $expected; unstaging, no commit (ticket ${ticket:-?})" >&2
      git -C "$dir" reset -q >/dev/null 2>&1 || true
      return 21
    fi
  else
    echo "scripted-commit: credential scan 2/2: gitleaks not on PATH, skipped (scanner 1 ran)" >&2
  fi
  if ! git -C "$dir" commit -q -m "$msg" >/dev/null 2>&1; then
    echo "scripted-commit: FAIL: git commit failed in $dir; unstaging to worktree-dirty (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 24
  fi
  local sha=""
  sha="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
  if [ -z "$sha" ]; then
    echo "scripted-commit: FAIL: committed but HEAD sha unreadable in $dir (ticket ${ticket:-?})" >&2
    return 24
  fi
  if ! git -C "$dir" push origin "$expected" >/dev/null 2>&1; then
    echo "scripted-commit: FAIL: git push origin $expected failed in $dir; local commit $sha exists and is NOT pushed (ticket ${ticket:-?}); push it manually or rerun" >&2
    printf '%s\n' "$sha"
    return 23
  fi
  echo "scripted-commit: pushed $expected $sha (ticket ${ticket:-?})" >&2
  printf '%s\n' "$sha"
  return 0
}
