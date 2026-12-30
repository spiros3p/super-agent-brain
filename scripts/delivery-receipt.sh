#!/usr/bin/env bash
# Zero-token delivery receipt builder (deerflow-port S4): assembles
# what is known about a ticket+head from the local ledgers —
# review-outcomes.tsv (verdict + evidence_class, ADR-016) and
# review-model-checks.tsv (as-run served model, S3) — into a stable
# markdown receipt. Absent evidence is named plainly under
# 'Not checked:'; the words verified/passed appear only for
# machine-proven facts (as-run verdict ok). Deterministic, offline,
# bash/awk only.
#
# Usage: delivery-receipt.sh --ticket <t> --repo <key> --head <sha>
#                            [--state-dir <dir>] [--out <file>]
# Canonical repo key: --repo is the wrapper's REPO_LOG run-dir key
# verbatim (opencode-exec.sh: 'platform' at the platform root, else
# the dispatch dir path relative to the platform root, e.g. a child
# repo dir name) — NOT a GitHub owner/repo slug. Callers holding only
# owner/repo (pr-notify.sh) derive the same key first: 'platform'
# when the platform root's own origin remote is that repo, else the
# repo basename (workspace child dirs live at the root by name).
# State-dir resolution mirrors pr-merge.sh merge_outcomes_state_dir:
# --state-dir wins; else $OPENCODE_EXEC_STATE only under
# ROLE_SCOPE_ALLOW_TESTS=1 (role_state_dir gating in role-scope.sh,
# the canonical helper — duplicated inline here deliberately: this
# builder stays standalone bash/awk by contract and never sources,
# so an alt-state env cannot inject evidence in production); else
# <root>/.opencode-exec.
# Default out: <state-dir>/runs/<queue_slug(repo)>__<ticket>/receipt.md
# (queue_slug sourced from queue-lib.sh beside this script when
# present — the same home opencode-exec.sh uses for its run dir —
# else the identical sed rule replicated here).
# Exit: 0 receipt written; 1 write failure; 2 usage. Missing ledgers
# are absent evidence, not an error.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TICKET=""; REPO=""; HEAD=""; STATE_DIR=""; OUT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --ticket|--repo|--head|--state-dir|--out)
      [ "$#" -ge 2 ] || { echo "delivery-receipt: $1 needs a value" >&2; exit 2; }
      case "$1" in
        --ticket) TICKET="$2" ;;
        --repo) REPO="$2" ;;
        --head) HEAD="$2" ;;
        --state-dir) STATE_DIR="$2" ;;
        --out) OUT="$2" ;;
      esac
      shift 2 ;;
    *) echo "delivery-receipt: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$TICKET" ] || { echo "delivery-receipt: --ticket required" >&2; exit 2; }
[ -n "$REPO" ] || { echo "delivery-receipt: --repo required" >&2; exit 2; }
[ -n "$HEAD" ] || { echo "delivery-receipt: --head required" >&2; exit 2; }

if [ -z "$STATE_DIR" ]; then
  if [ "${ROLE_SCOPE_ALLOW_TESTS:-}" = "1" ] && [ -n "${OPENCODE_EXEC_STATE:-}" ]; then
    STATE_DIR="$OPENCODE_EXEC_STATE"
  else
    STATE_DIR="$ROOT/.opencode-exec"
  fi
fi

_slug() {
  if [ -r "$SCRIPT_DIR/queue-lib.sh" ]; then
    # shellcheck disable=SC1091
    . "$SCRIPT_DIR/queue-lib.sh"
    queue_slug "$1"
  else
    printf '%s' "$1" | sed 's|/|__|g'
  fi
}

if [ -z "$OUT" ]; then
  OUT="$STATE_DIR/runs/$(_slug "$REPO")__$TICKET/receipt.md"
fi

_latest_outcome() { # prints "<outcome>\t<model>\t<evidence_class>" or empty
  local _f="$STATE_DIR/review-outcomes.tsv"
  [ -f "$_f" ] || return 0
  awk -F'\t' -v t="$TICKET" -v s="$HEAD" '
    NR==1 && $1=="ts_epoch" { next }
    $3==t && $4==s { outcome=$5; model=$6; cls=$8 }
    END { if (outcome != "") printf "%s\t%s\t%s", outcome, model, cls }
  ' "$_f"
}

_latest_asrun() { # prints "<verdict>\t<as_run>\t<configured>" or empty
  local _f="$STATE_DIR/review-model-checks.tsv"
  [ -f "$_f" ] || return 0
  awk -F'\t' -v t="$TICKET" -v s="$HEAD" '
    NR==1 && $1=="ts_epoch" { next }
    $2==t && $4==s { verdict=$7; asrun=$6; conf=$5 }
    END { if (verdict != "") printf "%s\t%s\t%s", verdict, asrun, conf }
  ' "$_f"
}

_out_row="$(_latest_outcome)"
_asrun_row="$(_latest_asrun)"

_outcome=""; _omodel=""; _oclass=""
if [ -n "$_out_row" ]; then
  _outcome="${_out_row%%$'\t'*}"
  _rest="${_out_row#*$'\t'}"
  _omodel="${_rest%%$'\t'*}"
  _oclass="${_rest#*$'\t'}"
fi
_asrun_verdict=""; _asrun_model=""; _asrun_conf=""
if [ -n "$_asrun_row" ]; then
  _asrun_verdict="${_asrun_row%%$'\t'*}"
  _rest="${_asrun_row#*$'\t'}"
  _asrun_model="${_rest%%$'\t'*}"
  _asrun_conf="${_rest#*$'\t'}"
fi

# Verdict line.
if [ -z "$_outcome" ]; then
  _verdict_line="verdict: not checked (no outcome row)"
elif [ "$_outcome" = "unverified" ]; then
  if [ -n "$_oclass" ]; then
    _verdict_line="verdict: unverified ($_oclass)"
  else
    _verdict_line="verdict: unverified (no evidence class recorded)"
  fi
else
  _verdict_line="verdict: $_outcome"
fi

# Reviewer model line. The word 'verified' appears ONLY when the
# as-run verdict is ok (machine-checked served==configured).
_model_disp=""
[ -n "$_omodel" ] && _model_disp="$_omodel"
[ -z "$_model_disp" ] && [ -n "$_asrun_conf" ] && _model_disp="$_asrun_conf"
_asrun_disp="not checked"
[ -n "$_asrun_model" ] && _asrun_disp="$_asrun_model"
_state_word="not checked"
if [ "$_asrun_verdict" = "ok" ]; then
  _state_word="verified"
elif [ "$_asrun_verdict" = "mismatch" ]; then
  _state_word="mismatch"
fi
if [ -n "$_model_disp" ]; then
  _model_line="reviewer model: $_model_disp (as-run $_asrun_disp, state $_state_word)"
else
  _model_line="reviewer model: not checked (as-run $_asrun_disp, state $_state_word)"
fi

# Acceptance lines: present evidence only. A mismatch is checked
# evidence (refusal-grade fact), listed here — never under Not checked.
_accept_lines=""
if [ -n "$_outcome" ]; then
  if [ -n "$_oclass" ]; then
    _accept_lines="${_accept_lines}- outcome row: $_outcome (evidence_class $_oclass)"$'\n'
  else
    _accept_lines="${_accept_lines}- outcome row: $_outcome (no evidence class recorded)"$'\n'
  fi
fi
if [ "$_asrun_verdict" = "ok" ]; then
  _accept_lines="${_accept_lines}- as-run row: ok (served model $_asrun_disp)"$'\n'
elif [ "$_asrun_verdict" = "mismatch" ]; then
  _accept_lines="${_accept_lines}- as-run mismatch: served '$_asrun_disp' != configured '${_asrun_conf:-$_model_disp}' (merge refusal-grade)"$'\n'
elif [ -n "$_asrun_verdict" ]; then
  _accept_lines="${_accept_lines}- as-run row: $_asrun_verdict"$'\n'
fi
[ -n "$_accept_lines" ] || _accept_lines="- none recorded"$'\n'

# Not checked lines: each ABSENT evidence item, named plainly.
_notchecked=""
[ -n "$_outcome" ] || _notchecked="${_notchecked}- no outcome row for ticket+head"$'\n'
if [ -z "$_asrun_verdict" ]; then
  _notchecked="${_notchecked}- no as-run row for ticket+head"$'\n'
elif [ "$_asrun_verdict" = "unknown" ]; then
  _notchecked="${_notchecked}- as-run unknown (no usable served-model evidence)"$'\n'
fi

_out_dir="$(dirname "$OUT")"
mkdir -p "$_out_dir" 2>/dev/null || { echo "delivery-receipt: cannot create $_out_dir" >&2; exit 1; }
chmod 700 "$_out_dir" 2>/dev/null || true
{
  printf '# Delivery receipt — %s\n' "$TICKET"
  printf 'repo: %s\n' "$REPO"
  printf 'head: %s\n' "$HEAD"
  printf 'ticket: %s\n' "$TICKET"
  printf '%s\n' "$_verdict_line"
  printf '%s\n' "$_model_line"
  printf 'acceptance:\n'
  printf '%s' "$_accept_lines"
  if [ -n "$_notchecked" ]; then
    printf 'Not checked:\n'
    printf '%s' "$_notchecked"
  fi
} >"$OUT" || { echo "delivery-receipt: cannot write $OUT" >&2; exit 1; }
exit 0
