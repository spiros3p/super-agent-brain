#!/usr/bin/env bash
# init.sh - non-interactive workspace init: detect service repos under a
# workspace dir and write scripts/workspace.conf + .gitignore entries.
# Usage: init.sh [--dir <workspace>] [--dry-run]   (default --dir = cwd)
# Never prompts (stdin ignored). Children only: the workspace dir itself
# is not listed even if it is a git repo. Exit: 0 ok, 1 detection/write
# failure, 2 usage.
set -euo pipefail

usage() {
  echo "Usage: init.sh [--dir <workspace>] [--dry-run]" >&2
}

DIR=""
DRY_RUN=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dir)
      [ "$#" -ge 2 ] || { echo "init.sh: --dir needs a value" >&2; usage; exit 2; }
      DIR="$2"; shift 2 ;;
    --dry-run)
      DRY_RUN=1; shift ;;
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

# Build the would-be workspace.conf in a temp file (outside the target tree).
NEWCONF="$(mktemp /tmp/init-conf.XXXXXX)" || { echo "init.sh: ERROR: mktemp failed" >&2; exit 1; }
trap 'rm -f "$NEWCONF"' EXIT
{
  printf '# WORKSPACE_SLUG=%s\n' "$SLUG"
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
} >"$NEWCONF" || { echo "init.sh: ERROR: cannot build workspace.conf content" >&2; exit 1; }

# .gitignore additions: names not already present (exact line or name/).
gitignore_missing() { # prints names to append; reads $GITIGNORE if present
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

echo "Done. Next: run scripts/bootstrap.sh to clone/fetch, then scripts/doctor.sh if present."
exit 0
