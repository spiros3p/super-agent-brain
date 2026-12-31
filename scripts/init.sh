#!/usr/bin/env bash
# init.sh - non-interactive workspace init: detect service repos under a
# workspace dir and write scripts/workspace.conf + .gitignore entries.
# Usage: init.sh [--dir <workspace>] [--dry-run] [--non-interactive]
#        (default --dir = cwd; --non-interactive is a documented no-op:
#        this script never prompts, PLAN/README promise the flag)
# Never prompts (stdin ignored). Children only: the workspace dir itself
# is not listed even if it is a git repo. Exit: 0 ok, 1 detection/write
# failure, 2 usage.
set -euo pipefail

usage() {
  echo "Usage: init.sh [--dir <workspace>] [--dry-run] [--non-interactive] [--owner-confirm-user <login>]" >&2
}

DIR=""
DRY_RUN=0
NONINTERACTIVE=0
OWNER_CONFIRM_USER_FLAG=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir)
      [ "$#" -ge 2 ] || { echo "init.sh: --dir needs a value" >&2; usage; exit 2; }
      DIR="$2"; shift 2 ;;
    --dry-run)
      DRY_RUN=1; shift ;;
    --non-interactive)
      NONINTERACTIVE=1; shift ;;  # never prompts (incl. the approver prompt below)
    --owner-confirm-user)
      [ "$#" -ge 2 ] || { echo "init.sh: --owner-confirm-user needs a value" >&2; usage; exit 2; }
      OWNER_CONFIRM_USER_FLAG="$2"; shift 2 ;;
    *)
      echo "init.sh: unknown arg $1" >&2; usage; exit 2 ;;
  esac
done
[ -n "$DIR" ] || DIR="$(pwd)"

if [ ! -d "$DIR" ]; then
  echo "init.sh: ERROR: workspace dir not found: $DIR" >&2
  exit 1
fi
# Resolve to an absolute, normalized path without requiring realpath.
DIR="$(cd "$DIR" && pwd)" || { echo "init.sh: ERROR: cannot enter dir: $DIR" >&2; exit 1; }
SLUG="$(basename "$DIR")"

# Scope scaffold source (sonnet-phase1 S3): template shipped beside this
# script's tree (scripts/../templates/). Resolved from BASH_SOURCE so a
# copied init.sh without its templates/ sibling degrades to a warning.
INIT_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCOPE_TEMPLATE="$INIT_SCRIPT_DIR/../templates/opencode-scope.json"

scaffold_scope_for() { # <child-dir> <dry-run 0|1>: copy template when absent; never overwrite
  local dest="$1/.opencode-scope.json"
  if [ -e "$dest" ]; then
    if [ "$2" = "1" ]; then
      echo "would leave existing scope config untouched: $dest"
    else
      echo "scope config exists, leaving untouched: $dest"
    fi
    return 0
  fi
  if [ "$2" = "1" ]; then
    echo "would scaffold $dest from templates/opencode-scope.json (commit it to the base branch: role-scope reads the base ref via API, so it must land on base to govern PRs)"
  elif [ -f "$SCOPE_TEMPLATE" ]; then
    cp "$SCOPE_TEMPLATE" "$dest" || { echo "init.sh: ERROR: cannot write $dest" >&2; return 1; }
    echo "scaffolded $dest from templates/opencode-scope.json - commit it to the base branch (role-scope reads the base ref via API, so it must land on base to govern PRs)"
  else
    echo "init.sh: WARN: scope template not found ($SCOPE_TEMPLATE); skipping scaffold for $dest" >&2
  fi
}

CONF_DIR="$DIR/scripts"
CONF="$CONF_DIR/workspace.conf"
GITIGNORE="$DIR/.gitignore"

detect_stack() { # <child-dir>: node|python|go|rust|unknown (first match wins)
  if [ -f "$1/package.json" ]; then echo node
  elif [ -f "$1/pyproject.toml" ] || [ -f "$1/setup.py" ] || [ -f "$1/requirements.txt" ]; then echo python
  elif [ -f "$1/go.mod" ]; then echo go
  elif [ -f "$1/Cargo.toml" ]; then echo rust
  else echo unknown
  fi
}

# Detection (read-only): immediate child dirs with a .git dir/file.
# Hidden children skipped; contents of the workspace's own scripts/ dir
# are never scanned (immediate children only, and "scripts" excluded).
NAMES=(); REMOTES=(); STACKS=()
shopt -s nullglob
for child in "$DIR"/*; do
  [ -d "$child" ] || continue
  case "$(basename "$child")" in
    .*) continue ;;
    scripts) continue ;;
  esac
  { [ -d "$child/.git" ] || [ -f "$child/.git" ]; } || continue
  name="$(basename "$child")"
  remote="$(git -C "$child" remote get-url origin 2>/dev/null || true)"
  NAMES+=("$name"); REMOTES+=("$remote"); STACKS+=("$(detect_stack "$child")")
done
shopt -u nullglob

echo "Workspace: $DIR"
echo "Detected service repos:"
if [ "${#NAMES[@]}" -eq 0 ]; then
  echo "  (none)"
else
  printf '  %-20s %-40s %s\n' "NAME" "REMOTE" "STACK"
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    remote_disp="${REMOTES[$i]:-MISSING}"
    printf '  %-20s %-40s %s\n' "${NAMES[$i]}" "$remote_disp" "${STACKS[$i]}"
    i=$((i + 1))
  done
fi

# Preserved keys: uncommented KEY=VALUE lines from any prior conf survive a
# rewrite verbatim (pins, ALLOWED_PROVIDERS, custom keys), EXCLUDING
# WORKSPACE_SLUG (regenerated above in commented form) and service
# dir|remote lines (regenerated from detection; they carry no '=' before
# any '|' and their names fail the KEY shape anyway). Duplicate keys: last
# value wins, re-emitted once, so a second run is byte-identical. The new
# generated block wins for its own keys (slug + service lines + the
# commented pin templates below, which stay empty/commented).
# Also preserved: commented-form "# KEY=value" lines with a non-empty value
# (the only form conf-lib.sh conf_value reads), EXCLUDING WORKSPACE_SLUG
# (regenerated) and empty-value template lines; a key already preserved
# uncommented wins over its commented form (no duplicates). Commented
# lines are re-emitted canonically ("# KEY=value") after the generated and
# uncommented-preserved blocks, so conf_value sees them.
PRES_KEYS=(); PRES_LINES=()
CPRES_KEYS=(); CPRES_LINES=()
MIGRATED_APPROVER=""
declare -A PRES_SEEN=()
declare -A CPRES_SEEN=()
if [ -f "$CONF" ]; then
  while IFS= read -r pline || [ -n "$pline" ]; do
    if [[ "$pline" =~ ^[[:space:]]*#[[:space:]]*([A-Z_][A-Z0-9_]*)=[[:space:]]*(.*)$ ]]; then
      ckey="${BASH_REMATCH[1]}"; cval="${BASH_REMATCH[2]}"
      [ -n "$cval" ] || continue
      [ "$ckey" = "WORKSPACE_SLUG" ] && continue
      # Approver migration (audit-fixes S2/U1): a tracked non-empty
      # OWNER_CONFIRM_USER is diverted to the local conf below instead
      # of being preserved into the regenerated tracked conf.
      if [ "$ckey" = "OWNER_CONFIRM_USER" ]; then MIGRATED_APPROVER="$cval"; continue; fi
      cline="# $ckey=$cval"
      if [ -n "${CPRES_SEEN[$ckey]:-}" ]; then
        ci=0
        while [ "$ci" -lt "${#CPRES_KEYS[@]}" ]; do
          if [ "${CPRES_KEYS[$ci]}" = "$ckey" ]; then CPRES_LINES[ci]="$cline"; break; fi
          ci=$((ci + 1))
        done
      else
        CPRES_SEEN["$ckey"]=1; CPRES_KEYS+=("$ckey"); CPRES_LINES+=("$cline")
      fi
      continue
    fi
    case "$pline" in '#'*) continue ;; '') continue ;; esac
    case "$pline" in *=*) ;; *) continue ;; esac
    pkey="${pline%%=*}"
    [[ "$pkey" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    [ "$pkey" = "WORKSPACE_SLUG" ] && continue
    if [ "$pkey" = "OWNER_CONFIRM_USER" ]; then MIGRATED_APPROVER="${pline#*=}"; continue; fi
    if [ -n "${PRES_SEEN[$pkey]:-}" ]; then
      # Replace the earlier occurrence in place (last value, first position).
      pi=0
      while [ "$pi" -lt "${#PRES_KEYS[@]}" ]; do
        if [ "${PRES_KEYS[$pi]}" = "$pkey" ]; then PRES_LINES[pi]="$pline"; break; fi
        pi=$((pi + 1))
      done
    else
      PRES_SEEN["$pkey"]=1; PRES_KEYS+=("$pkey"); PRES_LINES+=("$pline")
    fi
  done <"$CONF"
fi
# Uncommented wins: drop commented duplicates of uncommented-preserved keys.
if [ "${#CPRES_KEYS[@]}" -gt 0 ]; then
  CPRES_KEYS2=(); CPRES_LINES2=()
  ci=0
  while [ "$ci" -lt "${#CPRES_KEYS[@]}" ]; do
    if [ -z "${PRES_SEEN[${CPRES_KEYS[$ci]}]:-}" ]; then
      CPRES_KEYS2+=("${CPRES_KEYS[$ci]}"); CPRES_LINES2+=("${CPRES_LINES[$ci]}")
    fi
    ci=$((ci + 1))
  done
  if [ "${#CPRES_KEYS2[@]}" -gt 0 ]; then
    CPRES_KEYS=("${CPRES_KEYS2[@]}"); CPRES_LINES=("${CPRES_LINES2[@]}")
  else
    CPRES_KEYS=(); CPRES_LINES=()
    # MIGRATED_APPROVER capture (preservation loop above) is deliberately
    # NOT cleared here: shadow dedup outcome must never lose a diverted
    # approver (audit-fixes S2 fix — regression-proven approver loss).
  fi
fi

# Build the would-be workspace.conf in a temp file (outside the target tree).
NEWCONF="$(mktemp /tmp/init-conf.XXXXXX)" || { echo "init.sh: ERROR: mktemp failed" >&2; exit 1; }
trap 'rm -f "$NEWCONF"' EXIT
{
  printf '# WORKSPACE_SLUG=%s\n' "$SLUG"
  # Pin template comments mirror scripts/workspace.conf verbatim style so
  # a rewritten conf still documents the doctor.sh harness pins (S3).
  printf '# Harness version pins checked by scripts/doctor.sh: set a pin to the\n'
  printf '# expected version substring; doctor PASSes when the binary --version\n'
  printf '# output contains it, FAILs on mismatch, WARNs when unset/empty\n'
  printf '# (template clones expected unset).\n'
  printf '# HARNESS_DSH_PIN=\n'
  printf '# opencode binary is the npm package @opencode/cli (verified from\n'
  printf '# the installed package'\''s package.json); the wrapper needs its v2\n'
  printf '# flags (doctor FAILs when opencode run --help lacks --standalone).\n'
  printf '# HARNESS_OPENCODE_PIN=\n'
  printf '# Supervisor command for scripts/executor-mode.sh (commented-form key,\n'
  printf '# last non-empty wins). Unset/empty = plain supervisorctl resolved via\n'
  printf '# PATH. Hosts whose supervisor needs privilege escalation set the full\n'
  printf '# command here as whitespace-separated tokens (e.g. an escalation\n'
  printf '# prefix followed by supervisorctl) — write it in commented form:\n'
  printf '# "# SUPERVISOR_CMD=...".\n'
  printf '# SUPERVISOR_CMD=\n'
  printf '# Named required merge checks for scripts/pr-gate.sh (commented-form key,\n'
  printf '# last non-empty wins): comma-separated check contexts that must each be\n'
  printf '# present with conclusion/state SUCCESS (SKIPPED/NEUTRAL/absent refuse).\n'
  printf '# Example: PR_MERGE_REQUIRED_CHECKS=required-ci. A non-empty,\n'
  printf '# non-whitespace PR_MERGE_REQUIRED_CHECKS env var wins; set-but-empty or\n'
  printf '# whitespace-only env falls back to this conf value; explicit disable is\n'
  printf '# only unset env plus this key left empty/absent (legacy predicate).\n'
  printf '# PR_MERGE_REQUIRED_CHECKS=\n'
  printf '# Commit guards for scripts/scripted-commit.sh (audit-fixes S4/E3):\n'
  printf '# max newly-added files / max added+deleted diff lines per scripted\n'
  printf '# commit; junk-shaped new paths refuse regardless. Read ONLY from this\n'
  printf '# trusted platform conf (never the target repo'\''s own workspace.conf).\n'
  printf '# Empty/absent = defaults (50/5000); 0 disables that guard. Manual\n'
  printf '# owner commit is the override for legit junk-shaped paths (e.g. new\n'
  printf '# .log fixtures).\n'
  printf '# COMMIT_MAX_NEW_FILES=\n'
  printf '# COMMIT_MAX_DIFF_LINES=\n'
  printf '# Per-dispatch model spawn timeout in seconds for opencode-exec.sh\n'
  printf '# (sonnet-audit S5/E1): wraps ONLY the model spawn (GNU timeout,\n'
  printf '# TERM then KILL after 30s). Empty/absent = default 3600; 0 disables.\n'
  printf '# EXEC_TIMEOUT_SEC=\n'
  printf '# Owner-side model key-injecting proxy for opencode-exec.sh spawns\n'
  printf '# (sonnet-audit-2 P2-5): 1 starts scripts/model-proxy.py per dispatch on\n'
  printf '# 127.0.0.1 (child gets an ephemeral dummy token + provider baseURL\n'
  printf '# override; the real provider key stays owner-side in the auth file).\n'
  printf '# Empty/absent/0 = off (default: real auth.json symlink, no proxy).\n'
  printf '# EXEC_MODEL_PROXY=\n'
  printf '# Sandbox executor user for dropped-privilege spawns (sonnet-audit-2\n'
  printf '# P2-6a/6b): when set, executor children run as this user via setpriv\n'
  printf '# (provision with scripts/exec-user-setup.sh) and EXEC_MODEL_PROXY must\n'
  printf '# be 1 so the child never sees real provider keys. Empty/absent = off\n'
  printf '# (children run as the invoker uid; doctor WARNs).\n'
  printf '# EXEC_SANDBOX_USER=\n'
  printf '# Runtime root for sandbox model-state dirs (sonnet-audit-2 P2-6b):\n'
  printf '# commented-form absolute path; empty/absent = sibling of the state\n'
  printf '# root (<workspace>/.opencode-exec-sessions by default). Provisioned\n'
  printf '# by scripts/exec-user-setup.sh with 2770 group sabo-exec. Only used\n'
  printf '# when EXEC_SANDBOX_USER is set and the test-hook flag is off.\n'
  printf '# EXEC_RUNTIME_ROOT=\n'
  printf '# Per-user egress firewall for sandbox children (sonnet-audit-2 P2-7):\n'
  printf '# 1 requires EXEC_SANDBOX_USER and the provisioned rule (scripts/\n'
  printf '# exec-user-setup.sh --egress; iptables owner-match or nft skuid drop);\n'
  printf '# entry dies 64 fail-closed when enabled but unprovisioned. Empty/0=off\n'
  printf '# (doctor WARNs when a sandbox user is set: dropped children can reach\n'
  printf '# the network directly).\n'
  printf '# EXEC_EGRESS_FIREWALL=\n'
  printf '# VERIFY_CMD_<SLUG>: repo verify command (bash -c at repo top). The\n'
  printf '# post-build verify gate (v1 step 3) runs it after the agent exits;\n'
  printf '# unset = UNVERIFIED (rc24, work never lands done); failing = up to\n'
  printf '# 2 same-session repair turns, then failed. See workspace.conf.\n'
  printf '# VERIFY_CMD_<SLUG>=\n'
  printf '# EXEC_VERIFY_TIMEOUT_SEC: hard bound (seconds) for the post-build\n'
  printf '# verify run; empty/absent = 900, 0 = unbounded, non-numeric = blocked.\n'
  printf '# EXEC_VERIFY_TIMEOUT_SEC=\n'
  printf '# GitHub login of the human owner for HIGH-risk owner confirmation\n'
  printf '# (scripts/owner-confirm.sh, ADR-017): a HIGH brief proceeds only when a\n'
  printf '# comment/issue by exactly this login (case-sensitive) contains the exact\n'
  printf '# approval phrase SABO-APPROVE ticket=<t> brief-sha256=<hex> head=<40hex>\n'
  printf '# (printf %%s of the raw brief | sha256sum; head = git -C <dir> rev-parse HEAD);\n'
  printf '# the approval is single-use (consumed on dispatch, replay refused);\n'
  printf '# unset/empty refuses fail-closed before any gh call. The approver login\n'
  printf '# itself lives in gitignored scripts/workspace.local.conf (0600, written\n'
  printf '# by init --owner-confirm-user; local wins over this tracked line).\n'
  printf '# OWNER_CONFIRM_USER=\n'
  printf '# One line per platform service repository: <dir>|<git-remote>\n'
  printf '# Move your existing repositories into the workspace root (or list their git remotes here and run scripts/bootstrap.sh).\n'
  printf '# Blank lines and # comments are ignored.\n'
  printf '# Example:\n'
  printf '# web-app|git@github.com:your-org/web-app.git\n'
  printf '# api-service|git@github.com:your-org/api-service.git\n'
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    # Empty remote -> FILL placeholder, mirroring bootstrap.sh skip logic
    # (remote == FILL* or empty is skipped).
    printf '%s|%s\n' "${NAMES[$i]}" "${REMOTES[$i]:-FILL}"
    i=$((i + 1))
  done
  if [ "${#PRES_LINES[@]}" -gt 0 ]; then
    printf '# preserved from previous config\n'
    printf '%s\n' "${PRES_LINES[@]}"
  fi
  if [ "${#CPRES_LINES[@]}" -gt 0 ]; then
    printf '# preserved commented-form config from previous config\n'
    printf '%s\n' "${CPRES_LINES[@]}"
  fi
} >"$NEWCONF" || { echo "init.sh: ERROR: cannot build workspace.conf content" >&2; exit 1; }

# .gitignore additions: names not already present (exact line or name/).
gitignore_missing() { # prints names to append; reads $GITIGNORE if present
  if [ -f "$GITIGNORE" ] && grep -qxF -- "scripts/workspace.local.conf" "$GITIGNORE" 2>/dev/null; then
    :
  else
    printf '%s\n' "scripts/workspace.local.conf"
  fi
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    name="${NAMES[$i]}"
    if [ -f "$GITIGNORE" ] && { grep -qxF -- "$name" "$GITIGNORE" 2>/dev/null || grep -qxF -- "$name/" "$GITIGNORE" 2>/dev/null; }; then
      :
    else
      printf '%s\n' "$name"
    fi
    i=$((i + 1))
  done
}
ADDITIONS="$(gitignore_missing)"

# Approver local conf (audit-fixes S2/U1): resolution order flag >
# tty prompt (tty stdin only, never --non-interactive/non-tty) >
# migrated tracked value. Writes gitignored scripts/workspace.local.conf
# (0600) beside the generated workspace.conf; dry-run prints intent.
LOCAL_CONF="$CONF_DIR/workspace.local.conf"
_existing_local_approver=""
if [ -f "$LOCAL_CONF" ]; then
  _existing_local_approver="$(awk -v k="OWNER_CONFIRM_USER" '
    $0 ~ "^[[:space:]]*#[[:space:]]*" k "=" {
      v = substr($0, index($0, "=") + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      if (v != "") last = v
    }
    END { if (last != "") print last }
  ' "$LOCAL_CONF" 2>/dev/null || true)"
fi
_approver_login="$OWNER_CONFIRM_USER_FLAG"
_approver_migrated=0
if [ -z "$_approver_login" ] && [ "$NONINTERACTIVE" != "1" ] && [ -t 0 ]; then
  printf 'GitHub login for HIGH-risk owner approval (enter to skip): ' >/dev/tty 2>/dev/null || true
  IFS= read -r _approver_login </dev/tty 2>/dev/null || _approver_login=""
fi
if [ -z "$_approver_login" ] && [ -z "$_existing_local_approver" ] && [ -n "$MIGRATED_APPROVER" ]; then
  _approver_login="$MIGRATED_APPROVER"; _approver_migrated=1
fi
if [ -n "$_approver_login" ] && [ "$_approver_login" != "$_existing_local_approver" ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    if [ "$_approver_migrated" -eq 1 ]; then
      echo "would migrate tracked OWNER_CONFIRM_USER into $LOCAL_CONF (0600) and clear the tracked line"
    else
      echo "would write $LOCAL_CONF (0600) with OWNER_CONFIRM_USER=$_approver_login"
    fi
  else
    if ! mkdir -p "$CONF_DIR"; then
      echo "init.sh: ERROR: cannot create $CONF_DIR" >&2; exit 1
    fi
    _tmp_local="$(mktemp "$CONF_DIR/.workspace.local.conf.XXXXXX")" || { echo "init.sh: ERROR: cannot create temp local conf" >&2; exit 1; }
    printf '# OWNER_CONFIRM_USER=%s\n' "$_approver_login" >"$_tmp_local"
    chmod 600 "$_tmp_local" || { echo "init.sh: ERROR: cannot chmod local conf" >&2; rm -f "$_tmp_local"; exit 1; }
    mv "$_tmp_local" "$LOCAL_CONF" || { echo "init.sh: ERROR: cannot write $LOCAL_CONF" >&2; exit 1; }
    if [ "$_approver_migrated" -eq 1 ]; then
      echo "moved tracked approver into $LOCAL_CONF (gitignored; tracked line stays empty)"
    else
      echo "wrote approver local conf $LOCAL_CONF (0600, gitignored)"
    fi
  fi
fi

# gitleaks pinned install (audit-fixes S1): scripted-commit scanner 2
# is REQUIRED fail-closed, so install the pinned release when missing.
# sha256 verified against the pinned constants below (fetched from the
# v8.30.1 release checksums file at authoring time). Dry-run prints
# intent only; download/verify failure warns with the manual command
# and never fails init (doctor FAILs until gitleaks lands).
if ! command -v gitleaks >/dev/null 2>&1; then
  _gl_ver="8.30.1"
  _gl_os="$(uname -s)"; _gl_arch="$(uname -m)"
  _gl_asset=""; _gl_sha=""
  case "${_gl_os}-${_gl_arch}" in
    Linux-x86_64) _gl_asset="gitleaks_${_gl_ver}_linux_x64.tar.gz"; _gl_sha="551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb" ;;
    Linux-aarch64|Linux-arm64) _gl_asset="gitleaks_${_gl_ver}_linux_arm64.tar.gz"; _gl_sha="e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080" ;;
    Darwin-arm64) _gl_asset="gitleaks_${_gl_ver}_darwin_arm64.tar.gz"; _gl_sha="b40ab0ae55c505963e365f271a8d3846efbc170aa17f2607f13df610a9aeb6a5" ;;
    Darwin-x86_64) _gl_asset="gitleaks_${_gl_ver}_darwin_x64.tar.gz"; _gl_sha="dfe101a4db2255fc85120ac7f3d25e4342c3c20cf749f2c20a18081af1952709" ;;
  esac
  _gl_dest="${HOME}/.local/bin"
  if [ -n "$_gl_asset" ]; then
    _gl_url="https://github.com/gitleaks/gitleaks/releases/download/v${_gl_ver}/${_gl_asset}"
    if [ "$DRY_RUN" = "1" ]; then
      echo "init.sh: would install gitleaks v${_gl_ver} from ${_gl_url} (sha256 ${_gl_sha}) to ${_gl_dest}/gitleaks (dry-run)"
    else
      _gl_tmp="$(mktemp -d 2>/dev/null || true)"
      _gl_ok=0
      if [ -n "$_gl_tmp" ] && curl -fsSL --max-time 120 -o "$_gl_tmp/gl.tgz" "$_gl_url" && printf '%s  %s\n' "$_gl_sha" "$_gl_tmp/gl.tgz" | sha256sum -c - >/dev/null 2>&1; then
        mkdir -p "$_gl_dest" && tar -xzf "$_gl_tmp/gl.tgz" -C "$_gl_tmp" gitleaks && install -m 0755 "$_gl_tmp/gitleaks" "$_gl_dest/gitleaks" && _gl_ok=1
      fi
      if [ "$_gl_ok" = "1" ]; then
        echo "init.sh: installed gitleaks_${_gl_ver} to ${_gl_dest}/gitleaks (sha256 verified)"
      else
        echo "init.sh: WARN: pinned gitleaks_${_gl_ver} install failed (download/sha256); manual install: curl -fsSL ${_gl_url} -o /tmp/gl.tgz && printf '%s  %s\n' ${_gl_sha} /tmp/gl.tgz | sha256sum -c - && tar -xzf /tmp/gl.tgz -C ${_gl_dest} gitleaks" >&2
      fi
      [ -n "$_gl_tmp" ] && rm -rf "$_gl_tmp"
    fi
  else
    echo "init.sh: WARN: no pinned gitleaks asset for ${_gl_os}-${_gl_arch}; install manually from https://github.com/gitleaks/gitleaks/releases/tag/v${_gl_ver}" >&2
  fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "Dry run: would write $CONF:"
  echo "--- workspace.conf ---"
  cat "$NEWCONF"
  echo "--- end workspace.conf ---"
  if [ -f "$CONF" ] && cmp -s "$CONF" "$NEWCONF"; then
    echo "workspace.conf unchanged (would not rewrite; no .bak refresh)"
  elif [ -f "$CONF" ]; then
    echo "would preserve existing workspace.conf as workspace.conf.bak, then rewrite"
  else
    echo "would create workspace.conf (no existing file, no .bak)"
  fi
  echo "would update $GITIGNORE:"
  if [ -n "$ADDITIONS" ]; then
    printf 'would append:\n%s\n' "$ADDITIONS"
  else
    echo "would append: (nothing)"
  fi
  i=0
  while [ "$i" -lt "${#NAMES[@]}" ]; do
    scaffold_scope_for "$DIR/${NAMES[$i]}" 1
    i=$((i + 1))
  done
  if [ -f "$DIR/.githooks/pre-push" ]; then
    echo "would activate pre-push gate: git config core.hooksPath $DIR/.githooks (direct main pushes run the CI-equivalent local suite)"
  fi
  echo "Dry run: nothing written."
  exit 0
fi

# Write workspace.conf: .bak FIRST when content changes; identical file
# is left untouched and gets no new .bak (idempotent re-runs).
if ! mkdir -p "$CONF_DIR"; then
  echo "init.sh: ERROR: cannot create $CONF_DIR" >&2; exit 1
fi
if [ -f "$CONF" ] && cmp -s "$CONF" "$NEWCONF"; then
  echo "workspace.conf unchanged: $CONF"
else
  if [ -f "$CONF" ]; then
    echo "init.sh: WARNING: overwriting existing workspace.conf from the built-in template (stale-template risk) — review the result after init (init replacement lands in v1 step 9)" >&2
    if ! cp -p "$CONF" "$CONF.bak"; then
      echo "init.sh: ERROR: cannot backup $CONF to $CONF.bak" >&2; exit 1
    fi
  fi
  if ! cat "$NEWCONF" >"$CONF"; then
    echo "init.sh: ERROR: cannot write $CONF" >&2; exit 1
  fi
  echo "wrote $CONF"
fi

# Write .gitignore: append missing child names only, preserve the rest.
if [ -n "$ADDITIONS" ]; then
  if [ -f "$GITIGNORE" ] && [ -s "$GITIGNORE" ] && [ -n "$(tail -c 1 "$GITIGNORE" 2>/dev/null)" ]; then
    printf '\n' >>"$GITIGNORE" || { echo "init.sh: ERROR: cannot write $GITIGNORE" >&2; exit 1; }
  fi
  if ! printf '%s\n' "$ADDITIONS" >>"$GITIGNORE"; then
    echo "init.sh: ERROR: cannot write $GITIGNORE" >&2; exit 1
  fi
  echo "updated $GITIGNORE"
else
  echo ".gitignore unchanged: $GITIGNORE"
fi

# Scope scaffold (S3): child repos lacking .opencode-scope.json get the
# template copy (never overwrite an existing one); the printed
# commit-to-base instruction matters because role-scope.sh reads the
# base ref via API — an uncommitted scaffold governs nothing.
i=0
while [ "$i" -lt "${#NAMES[@]}" ]; do
  scaffold_scope_for "$DIR/${NAMES[$i]}" 0
  i=$((i + 1))
done

# Pre-push gate activation (owner directive 2026-12-29): when this workspace
# ships the tracked .githooks/pre-push and DIR is a git repo, point
# core.hooksPath at it so direct pushes to main run the CI-equivalent local
# suite before leaving the machine. Idempotent; dry-run prints intent only.
if [ -f "$DIR/.githooks/pre-push" ] && git -C "$DIR" rev-parse --git-dir >/dev/null 2>&1; then
  if ! git -C "$DIR" config core.hooksPath "$DIR/.githooks"; then
    echo "init.sh: ERROR: cannot set core.hooksPath in $DIR" >&2; exit 1
  fi
  echo "activated pre-push gate: core.hooksPath=$DIR/.githooks (direct main pushes run CI-equivalent local checks; bypass: git push --no-verify)"
fi

echo "Done. Next: run scripts/bootstrap.sh to clone/fetch, then scripts/doctor.sh if present."

# Owner-run ruleset offer (audit-p0 G4, printed only — init never prompts
# and never calls the API; the agent token lacks admin by design).
_ruleset_remote="$(git -C "$DIR" remote get-url origin 2>/dev/null || true)"
_ruleset_repo="${_ruleset_remote%.git}"
case "$_ruleset_repo" in
  *://*) _ruleset_repo="${_ruleset_repo#*://*/}" ;;
  *@*:*) _ruleset_repo="${_ruleset_repo##*:}" ;;
esac
case "$_ruleset_repo" in
  */*) ;;
  *) _ruleset_repo="<owner>/<repo>" ;;
esac
echo ""
echo "GitHub ruleset (one-time, owner-run — agent token lacks admin by design)"
echo "Skip this if a protect-main ruleset already exists (a duplicate POST creates a second ruleset)."
echo "When: before the first merge to the default branch through pr-merge.sh (it refuses default-branch merges without an active covering ruleset), or when doctor.sh --network warns 'ruleset-default-branch'."
echo "Note: PR_MERGE_ALLOWED_BASES cannot open the default branch — a verified active ruleset is required there."
echo "Run once as the repo owner (replace the placeholder if shown):"
echo "gh api --method POST repos/$_ruleset_repo/rulesets --input /dev/stdin <<'JSON'"
cat <<'JSON'
{
  "name": "protect-main",
  "target": "branch",
  "enforcement": "active",
  "conditions": {
    "ref_name": {
      "include": ["refs/heads/main", "refs/heads/dev"],
      "exclude": []
    }
  },
  "rules": [
    {
      "type": "pull_request",
      "parameters": {
        "required_approving_review_count": 0,
        "dismiss_stale_reviews_on_push": false,
        "require_code_owner_review": false,
        "require_last_push_approval": false,
        "required_review_thread_resolution": true
      }
    },
    {
      "type": "required_status_checks",
      "parameters": {
        "required_status_checks": [{"context": "offline-suite", "integration_id": 15368}],
        "strict_required_status_checks_policy": true
      }
    },
    {"type": "non_fast_forward"}
  ],
  "bypass_actors": []
}
JSON
echo "Notes: the required status check context \"offline-suite\" is a placeholder - adjust-per-repo: replace it with this repo's required check context before posting;"
echo "Notes: raise required_approving_review_count to 1 when reviews become GitHub approvals;"
echo "for owner emergencies add a bypass actor (type RepositoryRole or Team, actor_id of the owner)"
echo "to bypass_actors, or toggle enforcement off in repo Settings > Rules > Rulesets."
exit 0
