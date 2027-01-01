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
# Platform-root exemption (audit-p0 G7 must-fix): when <dir> IS the brain
# platform root (canonical compare vs this helper's repo root = parent of
# the scripts/ dir holding scripted-commit.sh), live orchestrator state
# ATTENTION.md/RISK-LOG.md is exempt everywhere: only effective (non-exempt)
# dirt counts toward the no-changes (10) check, and after `git add -A`
# the exempt paths are unstaged (`git reset -q -- ATTENTION.md
# RISK-LOG.md`) before scanning/committing. Exempt files stay dirty,
# unstaged, in the worktree. Non-root checkouts are unaffected.
#
# Credential gate, path refusals then two scanners in order:
#   0. Path-name refusal (audit-fixes S1; narrowed v1 step 2 C3): staged
#      paths matching REAL secret-file names only (any segment,
#      case-insensitive): .env or .env.* (EXCEPT *.example/*.sample
#      templates), *.pem, *.key, id_rsa* (exact id_rsa.pub carved out).
#      Source-shaped names (secrets*/credential* prefixes, .envrc,
#      .env-*, *.p12/*.pfx, id_ed25519*, .netrc, suffixed forms like
#      server.pem.bak) no longer refuse by name — content scanners
#      below still cover secret material under any name. Pure deletions
#      (D status) are NOT gated. Refuse BEFORE scanner 1, so a refused
#      path never reaches commit even when its content matches no
#      pattern. Test-fixture keys (e.g. testdata/test.key) refuse by
#      name by design and need a manual owner commit — deliberate
#      fail-closed. Manual owner commit is likewise the override for
#      legit junk-shaped paths.
#   0a. Junk-path refusal + count/size WARNINGS (audit-fixes S4/E3;
#      relaxed v1 step 2 C3): NEW paths only (A or R/C destination) in
#      the junk set (node_modules/__pycache__/.DS_Store segments only —
#      gitignore governs the rest) refuse rc21 BLOCKED-JUNK-PATH;
#      COMMIT_MAX_NEW_FILES (default 50) / COMMIT_MAX_DIFF_LINES
#      (default 5000) from workspace.conf (0 disables; non-numeric
#      rc24 staged-left) now WARN and proceed, never refuse. Lockfiles
#      (package-lock.json/yarn.lock/pnpm-lock.yaml/Cargo.lock/
#      Gemfile.lock/poetry.lock/Pipfile.lock basenames) are exempt from
#      the diff-line count.
#   1. sibling check-brief-secrets.sh per file on ADDED LINES ONLY of
#      the staged diff (-U0, label=<path>, exceptions from the BASE REF
#      copy of scripts/secret-exceptions.tsv; missing or nonzero ->
#      blocked; scanner error fails closed too).
#   2. gitleaks REQUIRED (absent -> unstage + rc24): version-defensive
#      invocation (`detect --source <staged-diff-tempfile>`, `--no-git`/
#      `--redact` included only when the installed version's help
#      advertises them).
# Which scanner(s) ran is logged to stderr. On a staged-scan block the
# helper unstages (`git reset` mixed), restoring the worktree-dirty state;
# no commit is created and no credential value is ever printed.
#
# Pre-push range scan (audit-p0 G7 should-fix): after committing, before
# pushing, gitleaks (if on PATH) also scans the range <base>..HEAD, where
# base resolves in order: (1) recorded branch.<expected-branch>.opencodeBase
# (wrappers record it at branch creation; resolved to its remote ref/sha),
# (2) @{upstream}, (3) origin/<expected-branch>, (4) origin/HEAD default
# base (symbolic-ref refs/remotes/origin/HEAD), (5) git empty tree
# (4b825dc...) last resort only. This catches secrets in PREVIOUS unpushed local
# commits (e.g. left behind by an exit-23 push failure) that the staged
# scan of the new commit cannot see. Version-defensive: `gitleaks git
# --log-opts=<range> [--redact]` when `gitleaks git --help` advertises
# --log-opts, else `gitleaks detect --no-git` on a tempfile holding
# `git diff <base> HEAD`. A range finding refuses the push and returns
# 21 with the commit left local (already committed, so no unstage step);
# the sha is named on stderr only. Callers map 21 as credential-blocked:
# staged-block takes the local wrapper's no-stash BLOCKED-CREDENTIAL
# ledger path, range-block leaves a clean tree + local commit (no ledger
# row), wrapper exit 1 either way. An
# empty range is logged and skipped.
#
# Stdout: ONLY the commit sha on success (0), and on push failure (23,
# where the local commit exists). All diagnostics go to stderr.
#
# Return codes:
#   0  pushed
#   10 no changes (effective porcelain empty; nothing staged)
#   21 credential-blocked (path-name refusal or staged scan: unstaged
#      restored, no commit; range-scan: commit stays local, unpushed)
#   22 wrong branch (not <expected-branch>, or main/dev/production)
#   23 push failed (local commit exists; sha printed, loud stderr)
#   24 other failure (bad args, not a git checkout, absent gitleaks,
#      commit failure;
#      commit failure unstages back to worktree-dirty; git status /
#      git diff --cached failure: loud 24, never 10 — a diff failure
#      happens before scanning and leaves staged changes staged)

SCRIPTED_COMMIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# conf_value for commit guards (audit-fixes S4); sibling lib, optional.
if [ -r "$SCRIPTED_COMMIT_DIR/conf-lib.sh" ]; then
  # shellcheck disable=SC1091
  . "$SCRIPTED_COMMIT_DIR/conf-lib.sh"
fi
# shellcheck disable=SC2015 # A&&B||C intended: empty root disables exemption
SCRIPTED_COMMIT_ROOT="$(cd "$SCRIPTED_COMMIT_DIR/.." 2>/dev/null && pwd -P || true)"

scripted_commit_message_of() { # <lane> <ticket>
  printf '%s(%s): sabo dispatch' "${1:-}" "${2:-}"
}

_scripted_secret_path_match() { # <path>: rc0 when any segment is secret-material by name
  local _rest="${1:-}" _seg=""
  while [ -n "$_rest" ]; do
    case "$_rest" in
      */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
      *) _seg="$_rest"; _rest="" ;;
    esac
    _seg="${_seg,,}"
    case "$_seg" in
      id_rsa.pub) continue ;; # public-key carve-out (not secret material)
    esac
    case "$_seg" in
      .env|.env.*)
        case "$_seg" in
          *.example|*.sample) ;; # template carve-out (v1 step 2 C3)
          *) return 0 ;;
        esac
        ;;
      *.pem|*.key|id_rsa*) return 0 ;;
    esac
  done
  return 1
}

_scripted_junk_path_match() { # <path>: rc0 when any segment is junk-shaped (new paths only; audit-fixes S4/E3)
  local _rest="${1:-}" _seg=""
  while [ -n "$_rest" ]; do
    case "$_rest" in
      */*) _seg="${_rest%%/*}"; _rest="${_rest#*/}" ;;
      *) _seg="$_rest"; _rest="" ;;
    esac
    _seg="${_seg,,}"
    case "$_seg" in
      node_modules|__pycache__|.ds_store) return 0 ;; # v1 step 2 C3: only these junk segments refuse
    esac
  done
  return 1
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
  # Platform-root test: canonical <dir> vs this helper's repo root.
  local dir_canon="" platform_root=0 effective=""
  # shellcheck disable=SC2015 # A&&B||C intended: empty canon never matches
  dir_canon="$(cd "$dir" 2>/dev/null && pwd -P || true)"
  if [ -n "$dir_canon" ] && [ -n "$SCRIPTED_COMMIT_ROOT" ] && [ "$dir_canon" = "$SCRIPTED_COMMIT_ROOT" ]; then
    platform_root=1
  fi
  local porcelain_rc=0
  porcelain="$(git -C "$dir" status --porcelain 2>/dev/null)" || porcelain_rc=$?
  if [ "$porcelain_rc" -ne 0 ]; then
    echo "scripted-commit: FAIL: git status --porcelain failed (exit $porcelain_rc) in $dir on $expected; refusing to treat as no-changes (ticket ${ticket:-?})" >&2
    return 24
  fi
  effective="$porcelain"
  if [ "$platform_root" -eq 1 ]; then
    effective="$(printf '%s\n' "$porcelain" | grep -vE '^.. (ATTENTION|RISK-LOG)\.md$' || true)"
  fi
  if [ -z "$effective" ]; then
    echo "scripted-commit: no changes in $dir on $expected; nothing staged (ticket ${ticket:-?})" >&2
    return 10
  fi
  if ! git -C "$dir" add -A >/dev/null 2>&1; then
    echo "scripted-commit: FAIL: git add -A failed in $dir (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 24
  fi
  if [ "$platform_root" -eq 1 ]; then
    # Exempt sweep: unstage live orchestrator state before scanning/
    # committing; it stays dirty-unstaged in the tree (G2 semantics).
    # Recompute effective dirt post-exclusion: staged-diff emptiness.
    git -C "$dir" reset -q -- ATTENTION.md RISK-LOG.md >/dev/null 2>&1 || true
    local quiet_rc=0
    git -C "$dir" diff --cached --quiet 2>/dev/null || quiet_rc=$?
    if [ "$quiet_rc" -gt 1 ]; then
      echo "scripted-commit: FAIL: git diff --cached --quiet failed (exit $quiet_rc) in $dir on $expected; leaving staged changes staged, no commit (ticket ${ticket:-?})" >&2
      return 24
    fi
    if [ "$quiet_rc" -eq 0 ]; then
      echo "scripted-commit: no effective changes in $dir on $expected after platform-root exempt exclusion; nothing staged (ticket ${ticket:-?})" >&2
      return 10
    fi
  fi
  local staged="" staged_rc=0
  staged="$(git -C "$dir" diff --cached --text 2>/dev/null)" || staged_rc=$?
  if [ "$staged_rc" -ne 0 ]; then
    # Fail closed before scanning: an empty-on-error diff would scan
    # clean and push a planted credential. Leave staged as-is.
    echo "scripted-commit: FAIL: git diff --cached --text failed (exit $staged_rc) in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
    return 24
  fi
  # Path-name refusal (audit-fixes S1, before scanner 1): staged paths
  # matching secret-material names refuse with staged-block semantics
  # (unstage, rc 21, no commit) naming paths only, never contents.
  # -z --name-status parsing (quoted-path bypass fix): plain
  # --name-only C-quotes non-ASCII/control paths and a quoted segment
  # would evade matching; NUL tokens never quote. Status token then
  # path token(s); R/C carry SOURCE then DESTINATION — gate the
  # destination only. Pure deletions (D) are not gated (removing a
  # tracked secret file must be committable). Refused paths print
  # %q-sanitized, never raw control bytes.
  local names_tmp="" names_rc=0 refused_paths="" junk_paths="" new_count=0 _st="" _spath="" _sdisplay=""
  names_tmp="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-names.XXXXXX" 2>/dev/null || true)"
  if [ -z "$names_tmp" ] || [ ! -f "$names_tmp" ]; then
    echo "scripted-commit: FAIL: cannot create staged-names temp file in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
    return 24
  fi
  git -C "$dir" diff --cached --name-status -z >"$names_tmp" 2>/dev/null || names_rc=$?
  if [ "$names_rc" -ne 0 ]; then
    echo "scripted-commit: FAIL: git diff --cached --name-status -z failed (exit $names_rc) in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
    rm -f "$names_tmp"
    return 24
  fi
  while IFS= read -r -d '' _st; do
    case "$_st" in
      [RC]*)
        IFS= read -r -d '' _spath || _spath=""
        IFS= read -r -d '' _spath || _spath=""
        ;;
      *)
        IFS= read -r -d '' _spath || _spath=""
        ;;
    esac
    [ -n "$_spath" ] || continue
    [ "$_st" = "D" ] && continue
    if _scripted_secret_path_match "$_spath"; then
      printf -v _sdisplay '%q' "$_spath"
      refused_paths="${refused_paths:+$refused_paths }$_sdisplay"
    fi
    case "$_st" in
      A|[RC]*)
        new_count=$((new_count + 1))
        if _scripted_junk_path_match "$_spath"; then
          printf -v _sdisplay '%q' "$_spath"
          junk_paths="${junk_paths:+$junk_paths }$_sdisplay"
        fi
        ;;
    esac
  done <"$names_tmp"
  rm -f "$names_tmp"
  if [ -n "$refused_paths" ]; then
    echo "scripted-commit: BLOCKED credential-blocked path(s) by name: $refused_paths; unstaging, no commit (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 21
  fi
  # Junk-path refusal (audit-fixes S4/E3, scanner 0): NEW paths only
  # (A or R/C destination, counted above) matching junk shapes refuse
  # rc21 before scanner 1; modifications/deletions of already-tracked
  # junk paths pass. Manual owner commit is the override.
  if [ -n "$junk_paths" ]; then
    echo "scripted-commit: BLOCKED-JUNK-PATH path(s) by name: $junk_paths; unstaging, no commit (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 21
  fi
  # Count/size guards (S4/E3): COMMIT_MAX_NEW_FILES (default 50) /
  # COMMIT_MAX_DIFF_LINES (default 5000) from the platform conf
  # ($SCRIPTED_COMMIT_ROOT/scripts/workspace.conf) commented-form keys
  # via conf_value; empty/absent -> default, 0 ->
  # guard disabled, non-numeric -> fail closed rc24 staged-left-staged
  # (mirrors the staged-diff failure above: never scan/commit on a
  # broken guard config, tree state untouched for manual inspection).
  local _max_new="" _max_lines="" _diff_lines="" _numstat_rc=0
  # Trusted source (S4 fix): limits come from the PLATFORM conf beside
  # this script (SCRIPTED_COMMIT_ROOT), never the target worktree — a
  # target repo cannot self-disable its guards with a same-commit
  # workspace.conf. Missing platform conf -> defaults.
  if command -v conf_value >/dev/null 2>&1; then
    _max_new="$(conf_value "$SCRIPTED_COMMIT_ROOT/scripts/workspace.conf" COMMIT_MAX_NEW_FILES)"
    _max_lines="$(conf_value "$SCRIPTED_COMMIT_ROOT/scripts/workspace.conf" COMMIT_MAX_DIFF_LINES)"
  fi
  case "$_max_new" in
    '') _max_new="50" ;;
    *[!0-9]*)
      echo "scripted-commit: FAIL: COMMIT_MAX_NEW_FILES must be a non-negative integer or 0 (got: $_max_new) in platform conf $SCRIPTED_COMMIT_ROOT/scripts/workspace.conf; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
      return 24 ;;
  esac
  case "$_max_lines" in
    '') _max_lines="5000" ;;
    *[!0-9]*)
      echo "scripted-commit: FAIL: COMMIT_MAX_DIFF_LINES must be a non-negative integer or 0 (got: $_max_lines) in platform conf $SCRIPTED_COMMIT_ROOT/scripts/workspace.conf; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
      return 24 ;;
  esac
  if [ "$_max_new" != "0" ] && [ "$new_count" -gt "$_max_new" ]; then
    # v1 step 2 C3: limits are WARNINGS (scaffold relax), never refusals.
    echo "scripted-commit: WARN: new-files=$new_count > COMMIT_MAX_NEW_FILES=$_max_new; proceeding (v1 step 2: count limits warn only) (ticket ${ticket:-?})" >&2
  fi
  if [ "$_max_lines" != "0" ]; then
    _diff_lines="$(git -C "$dir" diff --cached --numstat 2>/dev/null | awk '{ n = split($3, parts, "/"); b = parts[n]; if (b == "package-lock.json" || b == "yarn.lock" || b == "pnpm-lock.yaml" || b == "Cargo.lock" || b == "Gemfile.lock" || b == "poetry.lock" || b == "Pipfile.lock") next; if ($1 ~ /^[0-9]+$/) a += $1; if ($2 ~ /^[0-9]+$/) d += $2 } END { print a + d + 0 }')" || _numstat_rc=$?
    if [ "$_numstat_rc" -ne 0 ]; then
      echo "scripted-commit: FAIL: git diff --cached --numstat failed (exit $_numstat_rc) in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
      return 24
    fi
    case "$_diff_lines" in ''|*[!0-9]*) _diff_lines=0 ;; esac
    if [ "$_diff_lines" -gt "$_max_lines" ]; then
      # v1 step 2 C3: WARNING only (lockfiles already excluded above).
      echo "scripted-commit: WARN: diff-lines=$_diff_lines > COMMIT_MAX_DIFF_LINES=$_max_lines; proceeding (v1 step 2: size limits warn only) (ticket ${ticket:-?})" >&2
    fi
  fi
  # Scanner 1 (audit-fixes S1): per-file ADDED-LINES scan of the staged
  # diff (-U0, tracked via +++ b/ headers; +++ headers, context and
  # removed lines never scanned) through check-brief-secrets.sh
  # --label <path> --exceptions <base copy>. Exceptions come from the
  # BASE REF copy of scripts/secret-exceptions.tsv only (base resolved
  # exactly as the range scan below): a worktree-only exception can
  # never exempt a staged hit. Base lacking the file -> empty
  # exceptions (not an error); other git-show failures -> rc24.
  checker="$SCRIPTED_COMMIT_DIR/check-brief-secrets.sh"
  echo "scripted-commit: credential scan 1/2: check-brief-secrets.sh (staged added lines per file)" >&2
  if [ -f "$checker" ]; then
    local scan_base="" _sb_recorded="" _sb_up="" _sb_head="" exc_tmp="" exc_rc=0 diff0="" diff0_rc=0
    _sb_recorded="$(git -C "$dir" config --get "branch.$expected.opencodeBase" 2>/dev/null || true)"
    if [ -n "$_sb_recorded" ] && git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$_sb_recorded" >/dev/null 2>&1; then
      scan_base="origin/$_sb_recorded"
    elif [ -n "$_sb_recorded" ] && git -C "$dir" rev-parse --verify -q "${_sb_recorded}^{commit}" >/dev/null 2>&1; then
      scan_base="$_sb_recorded"
    fi
    if [ -z "$scan_base" ]; then
      _sb_up="$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
      if [ -n "$_sb_up" ]; then
        scan_base="$_sb_up"
      elif git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$expected" >/dev/null 2>&1; then
        scan_base="origin/$expected"
      else
        _sb_head="$(git -C "$dir" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null || true)"
        if [ -n "$_sb_head" ] && git -C "$dir" rev-parse --verify -q "$_sb_head" >/dev/null 2>&1; then
          scan_base="$_sb_head"
        else
          scan_base="4b825dc642cb6eb9a060e54bf8d69288fbe4904"
        fi
      fi
    fi
    exc_tmp="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-exceptions.XXXXXX" 2>/dev/null || true)"
    if [ -z "$exc_tmp" ] || [ ! -f "$exc_tmp" ]; then
      echo "scripted-commit: BLOCKED credential scan (cannot create exceptions temp file); unstaging, no commit" >&2
      git -C "$dir" reset -q >/dev/null 2>&1 || true
      return 21
    fi
    if [ "$scan_base" != "4b825dc642cb6eb9a060e54bf8d69288fbe4904" ] \
        && git -C "$dir" cat-file -e "${scan_base}:scripts/secret-exceptions.tsv" 2>/dev/null; then
      git -C "$dir" show "${scan_base}:scripts/secret-exceptions.tsv" >"$exc_tmp" 2>/dev/null || exc_rc=$?
      if [ "$exc_rc" -ne 0 ]; then
        echo "scripted-commit: FAIL: git show ${scan_base}:scripts/secret-exceptions.tsv failed (exit $exc_rc) in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
        rm -f "$exc_tmp"
        return 24
      fi
    fi
    diff0="$(git -C "$dir" diff --cached --text -U0 --no-color --no-ext-diff --no-textconv 2>/dev/null)" || diff0_rc=$?
    if [ "$diff0_rc" -ne 0 ]; then
      echo "scripted-commit: FAIL: git diff --cached -U0 failed (exit $diff0_rc) in $dir on $expected; refusing to scan/commit, leaving staged changes staged (ticket ${ticket:-?})" >&2
      rm -f "$exc_tmp"
      return 24
    fi
    scan_rc=0
    local _cur_file="" _added_tmp="" _dline="" _frc=0
    _added_tmp="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-added.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_added_tmp" ] || [ ! -f "$_added_tmp" ]; then
      echo "scripted-commit: BLOCKED credential scan (cannot create added-lines temp file); unstaging, no commit" >&2
      rm -f "$exc_tmp"
      git -C "$dir" reset -q >/dev/null 2>&1 || true
      return 21
    fi
    # Hunk-aware collector (audit-fixes S1 fix): outside hunks only
    # 'diff --git ' (flush + reset) and '+++ b/<path>' (set current
    # file) and '@@' hunk headers (enter hunk) are structural; INSIDE a
    # hunk every '+'-prefixed line is added content of the current file
    # — including lines whose content itself starts with '++ ', which a
    # naive +++-header match would mistake for a file header (bypass).
    local _in_hunk=0 _err_tmp=""
    _err_tmp="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-checkerr.XXXXXX" 2>/dev/null || true)"
    if [ -z "$_err_tmp" ] || [ ! -f "$_err_tmp" ]; then
      echo "scripted-commit: BLOCKED credential scan (cannot create checker-stderr temp file); unstaging, no commit" >&2
      rm -f "$_added_tmp" "$exc_tmp"
      git -C "$dir" reset -q >/dev/null 2>&1 || true
      return 21
    fi
    while IFS= read -r _dline || [ -n "${_dline:-}" ]; do
      # 'diff --git ' FIRST every iteration, regardless of hunk state:
      # a new file section flushes the previous file's accumulated
      # added lines (scan + stderr relay) and resets hunk state.
      # (Inside-hunk check would strand _in_hunk=1 forever after file 1
      # and mis-attribute every later file to file 1.)
      case "$_dline" in
        'diff --git '*)
          if [ -n "$_cur_file" ] && [ -s "$_added_tmp" ]; then
            _frc=0
            bash "$checker" --exceptions "$exc_tmp" --label "$_cur_file" <"$_added_tmp" >/dev/null 2>"$_err_tmp" || _frc=$?
            cat "$_err_tmp" >&2
            : >"$_err_tmp"
            if [ "$_frc" -ne 0 ]; then scan_rc="$_frc"; break; fi
          fi
          _cur_file=""; _in_hunk=0
          : >"$_added_tmp"
          continue
          ;;
      esac
      if [ "$_in_hunk" -eq 0 ]; then
        case "$_dline" in
          '+++ '*)
            _cur_file="${_dline#+++ }"
            [ "$_cur_file" = "/dev/null" ] && _cur_file=""
            case "$_cur_file" in b/*) _cur_file="${_cur_file#b/}" ;; esac
            : >"$_added_tmp"
            ;;
          '@@'*) _in_hunk=1 ;;
        esac
      else
        case "$_dline" in
          '@@'*) ;;
          '+'*)
            if [ -n "$_cur_file" ]; then
              printf '%s\n' "${_dline#+}" >>"$_added_tmp"
            fi
            ;;
        esac
      fi
    done <<<"$diff0"
    if [ "$scan_rc" -eq 0 ] && [ -n "$_cur_file" ] && [ -s "$_added_tmp" ]; then
      _frc=0
      bash "$checker" --exceptions "$exc_tmp" --label "$_cur_file" <"$_added_tmp" >/dev/null 2>"$_err_tmp" || _frc=$?
      cat "$_err_tmp" >&2
      [ "$_frc" -ne 0 ] && scan_rc="$_frc"
    fi
    rm -f "$_added_tmp" "$exc_tmp" "$_err_tmp"
  else
    scan_rc=2
    echo "scripted-commit: FAIL: missing sibling credential checker: $checker" >&2
  fi
  if [ "$scan_rc" -ne 0 ]; then
    echo "scripted-commit: BLOCKED credential scan (check-brief-secrets.sh exit $scan_rc) in $dir on $expected; unstaging, no commit (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 21
  fi
  # Scanner 2: gitleaks REQUIRED (audit-fixes S1; absent -> unstage + rc24).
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
    echo "scripted-commit: FAIL: gitleaks not on PATH; credential scanner 2 is required — install pinned gitleaks v8.30.1 (scripts/init.sh pinned install or https://github.com/gitleaks/gitleaks/releases/tag/v8.30.1); unstaging, no commit (ticket ${ticket:-?})" >&2
    git -C "$dir" reset -q >/dev/null 2>&1 || true
    return 24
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
  # Pre-push range scan (gitleaks only; see header): covers previous
  # unpushed local commits the staged scan cannot see. Any nonzero is a
  # block (fail closed): no push, commit stays local, return 21.
  gl="$(command -v gitleaks 2>/dev/null || true)"
  if [ -n "$gl" ]; then
    local range_base="" range="" upstream_ref="" recorded_base="" head_ref=""
    recorded_base="$(git -C "$dir" config --get "branch.$expected.opencodeBase" 2>/dev/null || true)"
    if [ -n "$recorded_base" ] && git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$recorded_base" >/dev/null 2>&1; then
      range_base="origin/$recorded_base"
    elif [ -n "$recorded_base" ] && git -C "$dir" rev-parse --verify -q "${recorded_base}^{commit}" >/dev/null 2>&1; then
      range_base="$recorded_base"
    fi
    if [ -z "$range_base" ]; then
      upstream_ref="$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
      if [ -n "$upstream_ref" ]; then
        range_base="$upstream_ref"
      elif git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$expected" >/dev/null 2>&1; then
        range_base="origin/$expected"
      else
        head_ref="$(git -C "$dir" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null || true)"
        if [ -n "$head_ref" ] && git -C "$dir" rev-parse --verify -q "$head_ref" >/dev/null 2>&1; then
          range_base="$head_ref"
        else
          range_base="4b825dc642cb6eb9a060e54bf8d69288fbee4904"
        fi
      fi
    fi
    range="$range_base..HEAD"
    if [ -z "$(git -C "$dir" rev-list -n 1 "$range" 2>/dev/null || true)" ]; then
      echo "scripted-commit: credential range scan skipped (empty range $range; nothing unpushed to scan)" >&2
    else
      local gl_git_help="" gl_git_flags=""
      gl_git_help="$("$gl" git --help 2>&1 || true)"
      scan_rc=0
      case "$gl_git_help" in
        *"--log-opts"*)
          case "$gl_git_help" in *"--redact"*) gl_git_flags=" --redact" ;; esac
          echo "scripted-commit: credential range scan: gitleaks ($gl git --log-opts=$range$gl_git_flags; version-defensive)" >&2
          # Intentional word-split: gl_git_flags is a fixed flag list.
          # shellcheck disable=SC2086
          (cd "$dir" && "$gl" git --log-opts="$range" $gl_git_flags >/dev/null 2>&1) || scan_rc=$?
          ;;
        *)
          local gl_logopts_help="" gl_logopts_flags="" rtmpf=""
          gl_logopts_help="$("$gl" detect --help 2>&1 || true)"
          case "$gl_logopts_help" in *"--no-git"*) gl_logopts_flags="$gl_logopts_flags --no-git" ;; esac
          case "$gl_logopts_help" in *"--redact"*) gl_logopts_flags="$gl_logopts_flags --redact" ;; esac
          echo "scripted-commit: credential range scan: gitleaks ($gl detect --source <range-diff>$gl_logopts_flags --no-git fallback; version-defensive)" >&2
          rtmpf="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-range.XXXXXX" 2>/dev/null || true)"
          if [ -z "$rtmpf" ] || [ ! -f "$rtmpf" ]; then
            scan_rc=2
          else
            git -C "$dir" diff --text "$range_base" HEAD >"$rtmpf" 2>/dev/null || scan_rc=$?
            if [ "$scan_rc" -eq 0 ]; then
              # Intentional word-split: fixed flag list built above.
              # shellcheck disable=SC2086
              "$gl" detect --source "$rtmpf" $gl_logopts_flags >/dev/null 2>&1 || scan_rc=$?
            fi
            rm -f "$rtmpf"
          fi
          ;;
      esac
      if [ "$scan_rc" -ne 0 ]; then
        echo "scripted-commit: BLOCKED credential range scan (gitleaks exit $scan_rc, range $range) in $dir on $expected; NOT pushing, local commit $sha stays local and unpushed (ticket ${ticket:-?})" >&2
        return 21
      fi
    fi
  else
    echo "scripted-commit: credential range scan: gitleaks not on PATH, skipped (staged scanner 1 ran)" >&2
  fi
  # PF5 local-only (v1 step 7): no origin configured -> the local
  # commit is the success endpoint; push skipped by design (scans above
  # already ran). Repos WITH origin keep the push below unchanged.
  if ! git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    echo "scripted-commit: local-only repo (no origin); local commit only $expected $sha (ticket ${ticket:-?})" >&2
    printf '%s\n' "$sha"
    return 0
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

scripted_push_range() { # <dir> <expected-branch> <ticket>: clean-ahead push (v1 step 2 C2): range-scan unpushed commits, then push; rc 0 pushed (sha on stdout), 10 nothing to push, 21 credential range block, 22 wrong/protected branch, 23 push failed (sha on stdout), 24 other
  local dir="${1:-}" expected="${2:-}" ticket="${3:-}"
  local cur="" sha="" remote_tip="" gl="" scan_rc=0 range_base="" range="" upstream_ref="" recorded_base="" head_ref=""
  if [ -z "$dir" ] || [ -z "$expected" ]; then
    echo "scripted-commit: usage: scripted_push_range <dir> <expected-branch> <ticket>" >&2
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
  sha="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
  if [ -z "$sha" ]; then
    echo "scripted-commit: FAIL: HEAD sha unreadable in $dir (ticket ${ticket:-?})" >&2
    return 24
  fi
  # PF5: ls-remote guarded by origin presence (no origin -> empty tip,
  # local-only success endpoint below after the range scan).
  if git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    remote_tip="$(git -C "$dir" ls-remote origin "refs/heads/$expected" 2>/dev/null | awk 'NR==1{print $1}')" || true # authoritative; failure -> empty -> push attempt surfaces rc23 fail-closed
  fi
  if [ -n "$remote_tip" ] && [ "$remote_tip" = "$sha" ]; then
    echo "scripted-commit: no unpushed commits on $expected (ticket ${ticket:-?}); nothing to push" >&2
    return 10
  fi
  # Range base resolution mirrors scripted_commit_push (recorded base ->
  # @{upstream} -> origin/<expected> -> origin/HEAD -> empty tree).
  recorded_base="$(git -C "$dir" config --get "branch.$expected.opencodeBase" 2>/dev/null || true)"
  if [ -n "$recorded_base" ] && git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$recorded_base" >/dev/null 2>&1; then
    range_base="origin/$recorded_base"
  elif [ -n "$recorded_base" ] && git -C "$dir" rev-parse --verify -q "${recorded_base}^{commit}" >/dev/null 2>&1; then
    range_base="$recorded_base"
  fi
  if [ -z "$range_base" ]; then
    upstream_ref="$(git -C "$dir" rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null || true)"
    if [ -n "$upstream_ref" ]; then
      range_base="$upstream_ref"
    elif git -C "$dir" rev-parse --verify -q "refs/remotes/origin/$expected" >/dev/null 2>&1; then
      range_base="origin/$expected"
    else
      head_ref="$(git -C "$dir" symbolic-ref refs/remotes/origin/HEAD 2>/dev/null || true)"
      if [ -n "$head_ref" ] && git -C "$dir" rev-parse --verify -q "$head_ref" >/dev/null 2>&1; then
        range_base="$head_ref"
      elif git -C "$dir" rev-parse --verify -q "refs/heads/main^{commit}" >/dev/null 2>&1; then
        range_base="main" # PF5 local-only: local base before the empty-tree last resort
      elif git -C "$dir" rev-parse --verify -q "refs/heads/dev^{commit}" >/dev/null 2>&1; then
        range_base="dev"
      elif git -C "$dir" rev-parse --verify -q "refs/heads/master^{commit}" >/dev/null 2>&1; then
        range_base="master"
      else
        range_base="4b825dc642cb6eb9a060e54bf8d69288fbe4904"
      fi
    fi
  fi
  range="$range_base..HEAD"
  if [ -z "$(git -C "$dir" rev-list -n 1 "$range" 2>/dev/null || true)" ]; then
    echo "scripted-commit: no unpushed commits in range $range (ticket ${ticket:-?}); nothing to push" >&2
    return 10
  fi
  gl="$(command -v gitleaks 2>/dev/null || true)"
  if [ -n "$gl" ]; then
    local gl_git_help="" gl_git_flags=""
    gl_git_help="$("$gl" git --help 2>&1 || true)"
    scan_rc=0
    case "$gl_git_help" in
      *"--log-opts"*)
        case "$gl_git_help" in *"--redact"*) gl_git_flags=" --redact" ;; esac
        echo "scripted-commit: credential range scan: gitleaks ($gl git --log-opts=$range$gl_git_flags; version-defensive)" >&2
        # shellcheck disable=SC2086 # intentional word-split: fixed flag list
        (cd "$dir" && "$gl" git --log-opts="$range" $gl_git_flags >/dev/null 2>&1) || scan_rc=$?
        ;;
      *)
        local gl_logopts_help="" gl_logopts_flags="" rtmpf=""
        gl_logopts_help="$("$gl" detect --help 2>&1 || true)"
        case "$gl_logopts_help" in *"--no-git"*) gl_logopts_flags="$gl_logopts_flags --no-git" ;; esac
        case "$gl_logopts_help" in *"--redact"*) gl_logopts_flags="$gl_logopts_flags --redact" ;; esac
        echo "scripted-commit: credential range scan: gitleaks ($gl detect --source <range-diff>$gl_logopts_flags --no-git fallback; version-defensive)" >&2
        rtmpf="$(mktemp "${TMPDIR:-/tmp}/scripted-commit-range.XXXXXX" 2>/dev/null || true)"
        if [ -z "$rtmpf" ] || [ ! -f "$rtmpf" ]; then
          scan_rc=2
        else
          git -C "$dir" diff --text "$range_base" HEAD >"$rtmpf" 2>/dev/null || scan_rc=$?
          if [ "$scan_rc" -eq 0 ]; then
            # shellcheck disable=SC2086 # intentional word-split: fixed flag list
            "$gl" detect --source "$rtmpf" $gl_logopts_flags >/dev/null 2>&1 || scan_rc=$?
          fi
          rm -f "$rtmpf"
        fi
        ;;
    esac
    if [ "$scan_rc" -ne 0 ]; then
      echo "scripted-commit: BLOCKED credential range scan (gitleaks exit $scan_rc, range $range) in $dir on $expected; NOT pushing, local commit $sha stays local and unpushed (ticket ${ticket:-?})" >&2
      return 21
    fi
  else
    # Required-gitleaks doctrine (v1 step 2 fix SHOULD 2): push_range
    # commits were never staged-scanned in THIS run; absent gitleaks
    # means unscanned commits would push -- fail closed rc24.
    echo "scripted-commit: FAIL: gitleaks not on PATH; credential range scan is required for clean-ahead pushes (install pinned gitleaks v8.30.1); refusing to push unscanned commits (ticket ${ticket:-?})" >&2
    return 24
  fi
  # PF5 local-only: range scan above ran; no origin -> local commit is
  # the endpoint (success), push skipped by design.
  if ! git -C "$dir" remote get-url origin >/dev/null 2>&1; then
    echo "scripted-commit: local-only repo (no origin); local commit only $expected $sha (ticket ${ticket:-?})" >&2
    printf '%s\n' "$sha"
    return 0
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
