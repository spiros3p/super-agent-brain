#!/usr/bin/env bash
# GitHub agent-token scope check + snapshot writer (audit-p0 G4, IDEA-058).
# --snapshot FILE: atomic TSV cache for dispatch-guard preflight (guard reads
# only, never calls this script or the network). Contract: line1
# `# token-scope<TAB>1`, line2 header `ts_epoch<TAB>verdict<TAB>kind<TAB>bad_scopes`,
# one data row: verdict PASS|WARN|FAIL, kind classic|fine-grained|classic-or-unknown,
# bad_scopes = comma-joined offending scopes (FAIL) or extra scopes outside the
# minimum set {repo} (WARN), or '-' when none / unverifiable.
# Minimum set: {repo} (+workflow only if pushing .github/workflows changes).
# Fine-grained/App tokens expose no X-OAuth-Scopes header: verdict WARN
# kind=fine-grained and scopes are unverifiable from that header.
# FAIL if any classic scope matches admin*, contains org, or == delete_repo.
# HTTP 401 -> FAIL bad=token-invalid written; 403/404 -> FAIL bad=no-repo-access
# written. Any other failure (transport, no token, gh missing, underivble repo,
# write failure) writes NOTHING and exits 4, leaving any prior snapshot
# byte-identical. Exit: 0 verdict PASS/WARN written, 1 verdict FAIL written,
# 4 no-write error, 64 usage.
# Token source mirrors gh-agent.sh (env file, else GH_TOKEN already in env;
# never the ambient gh session): ${GH_AGENT_ENV:-~/.config/<slug>/gh-agent.env}
# with slug from conf-lib workspace_slug, GH_TOKEN from that file or env.
# Seams (documented): TOKEN_SCOPE_GH_BIN overrides the gh binary (default gh);
# TOKEN_SCOPE_ROOT overrides repo root (default: parent of scripts/).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${TOKEN_SCOPE_ROOT:-$(dirname "$SCRIPT_DIR")}"
GH_BIN="gh"
# Gated env hook (P2-1): TOKEN_SCOPE_GH_BIN honored only under
# ROLE_SCOPE_ALLOW_TESTS=1 -- inline exact predicate (same semantics as
# conf-lib test_hook_allowed; this read precedes the conf-lib source).
if [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ]; then GH_BIN="${TOKEN_SCOPE_GH_BIN:-$GH_BIN}"; fi
REPO_ARG=""
SNAPSHOT=""
SNAP_TMP=""

cleanup_snapshot_tmp() {
  if [ -n "$SNAP_TMP" ]; then
    rm -f -- "$SNAP_TMP"
  fi
}
trap cleanup_snapshot_tmp EXIT

usage() {
  printf '%s\n' \
    'Usage: token-scope-check.sh --snapshot FILE [--repo owner/repo]' \
    '' \
    'Checks the agent token scopes via one gh api call and atomically writes' \
    'the verdict snapshot described in the header contract.' \
    'Exit: 0 PASS/WARN written, 1 FAIL written, 4 no-write error, 64 usage.'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --snapshot)
      if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
        echo "token-scope-check: --snapshot needs a path" >&2; usage >&2; exit 64
      fi
      SNAPSHOT="$2"; shift 2 ;;
    --repo)
      if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
        echo "token-scope-check: --repo needs owner/repo" >&2; usage >&2; exit 64
      fi
      REPO_ARG="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "token-scope-check: unknown argument: $1" >&2; usage >&2; exit 64 ;;
  esac
done

if [ -z "$SNAPSHOT" ]; then
  echo "token-scope-check: --snapshot is required" >&2; usage >&2; exit 64
fi
if [ -d "$SNAPSHOT" ]; then
  echo "token-scope-check: cannot write snapshot: $SNAPSHOT" >&2
  exit 4
fi
case "$REPO_ARG" in
  ''|*/*) ;;
  *)
    echo "token-scope-check: --repo must be owner/repo: $REPO_ARG" >&2
    exit 64 ;;
esac

# gh missing -> no-write error (exit 4).
case "$GH_BIN" in
  */*)
    [ -x "$GH_BIN" ] || { echo "token-scope-check: gh binary not executable: $GH_BIN" >&2; exit 4; } ;;
  *)
    command -v "$GH_BIN" >/dev/null 2>&1 || { echo "token-scope-check: gh binary not found: $GH_BIN" >&2; exit 4; } ;;
esac

# Token source: mirror gh-agent.sh. Never fall back to the ambient gh session.
# shellcheck source=conf-lib.sh
. "$SCRIPT_DIR/conf-lib.sh"
# shellcheck source=env-lib.sh
. "$SCRIPT_DIR/env-lib.sh"
WORKSPACE_SLUG="${WORKSPACE_SLUG:-$(workspace_slug "$ROOT")}"
ENV_FILE="${GH_AGENT_ENV:-$HOME/.config/$WORKSPACE_SLUG/gh-agent.env}"
_preset_token="${GH_TOKEN:-}"
if [ -f "$ENV_FILE" ]; then
  load_env_file "$ENV_FILE" || { echo "token-scope-check: cannot parse $ENV_FILE as data; no snapshot written" >&2; exit 4; }
  if [ -z "${GH_TOKEN:-}" ] && [ -n "$_preset_token" ]; then
    GH_TOKEN="$_preset_token"
  fi
elif [ -n "$_preset_token" ]; then
  GH_TOKEN="$_preset_token"
fi
if [ -z "${GH_TOKEN:-}" ]; then
  echo "token-scope-check: no agent token configured (no GH_TOKEN in env or $ENV_FILE)" >&2
  exit 4
fi
export GH_TOKEN

# Repo: explicit arg, else derived from git remote origin of the repo root.
derive_repo() { # <remote-url> -> owner/repo on stdout or empty
  local r="${1%.git}"
  case "$r" in
    *://*) r="${r#*://*/}" ;;
    *@*:*) r="${r##*:}" ;;
  esac
  case "$r" in
    */*) printf '%s\n' "$r" ;;
    *) printf '' ;;
  esac
}
if [ -n "$REPO_ARG" ]; then
  REPO_SLUG="$REPO_ARG"
else
  _remote="$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)"
  REPO_SLUG="$(derive_repo "$_remote")"
fi
if [ -z "$REPO_SLUG" ]; then
  echo "token-scope-check: cannot derive owner/repo (pass --repo or set git remote origin in $ROOT)" >&2
  exit 4
fi

write_snapshot() { # <verdict> <kind> <bad_scopes>
  local verdict="$1" kind="$2" bad="$3" snap_dir ts_epoch
  snap_dir="$(dirname -- "$SNAPSHOT")"
  ts_epoch="$(date -u +%s)"
  if ! SNAP_TMP="$(mktemp "$snap_dir/.token-scope.XXXXXX" 2>/dev/null)"; then
    echo "token-scope-check: cannot write snapshot: $SNAPSHOT" >&2
    exit 4
  fi
  if ! {
    printf '# token-scope\t1\n'
    printf 'ts_epoch\tverdict\tkind\tbad_scopes\n'
    printf '%s\t%s\t%s\t%s\n' "$ts_epoch" "$verdict" "$kind" "$bad"
  } >"$SNAP_TMP"; then
    echo "token-scope-check: cannot write snapshot: $SNAPSHOT" >&2
    exit 4
  fi
  if ! mv -f -- "$SNAP_TMP" "$SNAPSHOT" 2>/dev/null; then
    echo "token-scope-check: cannot write snapshot: $SNAPSHOT" >&2
    exit 4
  fi
  SNAP_TMP=""
  printf 'token-scope: %s kind=%s bad_scopes=%s repo=%s\n' "$verdict" "$kind" "$bad" "$REPO_SLUG"
}

# One call. Capture combined output; gh -i prints headers on stdout, errors
# (with the HTTP status line) may land on either stream.
gh_rc=0
gh_out="$(GH_TOKEN="$GH_TOKEN" "$GH_BIN" api -i "repos/$REPO_SLUG" 2>&1)" || gh_rc=$?

http_status=""
if printf '%s\n' "$gh_out" | grep -qE '^HTTP/'; then
  http_status="$(printf '%s\n' "$gh_out" | awk '/^HTTP\// { print $2; exit }')"
fi

if [ "$gh_rc" -ne 0 ]; then
  case "$http_status" in
    401)
      write_snapshot FAIL classic-or-unknown token-invalid
      exit 1 ;;
    403|404)
      write_snapshot FAIL classic-or-unknown no-repo-access
      exit 1 ;;
    '')
      # No HTTP status surfaced: gh's own error line may still name it.
      if printf '%s\n' "$gh_out" | grep -qE 'HTTP 401|Bad credentials'; then
        write_snapshot FAIL classic-or-unknown token-invalid
        exit 1
      elif printf '%s\n' "$gh_out" | grep -qE 'HTTP 403|HTTP 404|Not Found'; then
        write_snapshot FAIL classic-or-unknown no-repo-access
        exit 1
      fi
      echo "token-scope-check: transport failure calling gh api repos/$REPO_SLUG (exit $gh_rc); no snapshot written" >&2
      exit 4 ;;
    *)
      echo "token-scope-check: gh api repos/$REPO_SLUG returned HTTP $http_status (exit $gh_rc); no snapshot written" >&2
      exit 4 ;;
  esac
fi

# Success (HTTP 200, or rc 0 with no status line from a stub): scope header.
scope_line="$(printf '%s\n' "$gh_out" | awk 'tolower($0) ~ /^x-oauth-scopes:/ { sub(/^[^:]*:[[:space:]]*/, ""); sub(/\r$/, ""); print; exit }')"
if [ -z "$scope_line" ]; then
  echo "token-scope-check: no X-OAuth-Scopes header (fine-grained/App token); scopes unverifiable" >&2
  write_snapshot WARN fine-grained -
  exit 0
fi

offenders=""
extras=""
old_ifs="$IFS"
IFS=','
# shellcheck disable=SC2086
set -- $scope_line
IFS="$old_ifs"
for scope in "$@"; do
  # Trim spaces (and a stray CR) around each scope.
  scope="${scope#"${scope%%[![:space:]]*}"}"
  scope="${scope%"${scope##*[![:space:]]}"}"
  scope="${scope%$'\r'}"
  [ -n "$scope" ] || continue
  bad_scope=0
  case "$scope" in
    admin*|*org*|delete_repo) bad_scope=1 ;;
  esac
  if [ "$bad_scope" -eq 1 ]; then
    offenders="${offenders}${offenders:+,}$scope"
  elif [ "$scope" != "repo" ]; then
    extras="${extras}${extras:+,}$scope"
  fi
done

if [ -n "$offenders" ]; then
  echo "token-scope-check: dangerous scopes present: $offenders (minimum set is {repo})" >&2
  write_snapshot FAIL classic "$offenders"
  exit 1
fi
if [ -n "$extras" ]; then
  echo "token-scope-check: scopes outside minimum set {repo} (+workflow only for .github/workflows pushes): $extras" >&2
  write_snapshot WARN classic "$extras"
  exit 0
fi
write_snapshot PASS classic -
exit 0
