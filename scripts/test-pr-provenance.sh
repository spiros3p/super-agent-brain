#!/usr/bin/env bash
# Offline tests for pr-create.sh gate, pr-merge.sh, check-pr-provenance.sh.
# Run: bash scripts/test-pr-provenance.sh (no network; gh-agent is faked).
set -euo pipefail

HERE="$(dirname "${BASH_SOURCE[0]}")"

pass=0; fail=0
check() { # check <name> <got> <want>
  if [ "$2" = "$3" ]; then pass=$((pass+1)); printf 'ok   %s\n' "$1";
  else fail=$((fail+1)); printf 'FAIL %s\n  got:  %s\n  want: %s\n' "$1" "$2" "$3"; fi
}

# Fake gh-agent: data-driven via $FAKE_DIR (body-<pr>, base-<pr>, list),
# logs every call to $FAKE_LOG, captures edited bodies.
Tworking="$(mktemp -d)"
trap 'rm -rf "$Tworking"' EXIT INT TERM
FAKE_DIR="$Tworking/fake"; FAKE_LOG="$Tworking/calls.log"
mkdir -p "$FAKE_DIR"
cat >"$Tworking/fake-gh.sh" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_LOG"
op1="${1:-}"; op2="${2:-}"
case "$op1 $op2" in
  "pr view")
    pr="$3"; shift 3
    field=""
    while [ $# -gt 0 ]; do case "$1" in --json) field="$2"; shift 2 ;; *) shift ;; esac; done
    case "$field" in
      *statusCheckRollup*)
        # Shared-lib detail fetch (pr-gate.sh): head = sha-<pr> else constant
        # deadbeef; rollup = rollup-<pr> else one SUCCESS check (green default
        # keeps pre-G1 fixtures reaching their original assertions).
        if [ -f "$FAKE_DIR/sha-$pr" ]; then dhead="$(cat "$FAKE_DIR/sha-$pr")"; else dhead="deadbeef"; fi
        if [ -f "$FAKE_DIR/rollup-$pr" ]; then droll="$(cat "$FAKE_DIR/rollup-$pr")"; else droll='[{"conclusion":"SUCCESS"}]'; fi
        dbody=""; if [ -f "$FAKE_DIR/body-$pr" ]; then dbody="$(cat "$FAKE_DIR/body-$pr")"; fi
        dbase="dev"; if [ -f "$FAKE_DIR/base-$pr" ]; then dbase="$(cat "$FAKE_DIR/base-$pr")"; fi
        # baseRefOid mirrors the standalone baseRefOid clause below (oidempty
        # -> "", basefail -> exit 9, oid-<pr>, else base-<pr>, else devsha).
        if [ -f "$FAKE_DIR/oidempty-$pr" ]; then doid=""; elif [ -f "$FAKE_DIR/basefail-$pr" ]; then exit 9; elif [ -f "$FAKE_DIR/oid-$pr" ]; then doid="$(cat "$FAKE_DIR/oid-$pr")"; elif [ -f "$FAKE_DIR/base-$pr" ]; then doid="$(cat "$FAKE_DIR/base-$pr")"; else doid="devsha"; fi
        HEADV="$dhead" ROLLV="$droll" BODYV="$dbody" BASEV="$dbase" OIDV="$doid" python3 -c 'import json,os,sys; print(json.dumps({"number":int(sys.argv[1]),"title":"x","body":os.environ["BODYV"],"headRefName":"opencode/t1","headRefOid":os.environ["HEADV"],"baseRefName":os.environ["BASEV"],"baseRefOid":os.environ["OIDV"],"statusCheckRollup":json.loads(os.environ["ROLLV"])}))' "$pr"
        ;;
      body) cat "$FAKE_DIR/body-$pr" ;;
      baseRefName) if [ -f "$FAKE_DIR/basefail-$pr" ]; then exit 9; fi; if [ -f "$FAKE_DIR/base-$pr" ]; then cat "$FAKE_DIR/base-$pr"; else printf 'dev\n'; fi ;;
      baseRefOid) if [ -f "$FAKE_DIR/oidempty-$pr" ]; then printf ''; exit 0; fi; if [ -f "$FAKE_DIR/basefail-$pr" ]; then exit 9; fi; if [ -f "$FAKE_DIR/oid-$pr" ]; then cat "$FAKE_DIR/oid-$pr"; elif [ -f "$FAKE_DIR/base-$pr" ]; then cat "$FAKE_DIR/base-$pr"; else printf 'devsha\n'; fi ;;
      mergeCommit) printf '%s\n' "${FAKE_SHA:-deadbeef}" ;;
      headRefOid) if [ -f "$FAKE_DIR/sha-$pr" ]; then cat "$FAKE_DIR/sha-$pr"; else printf '%s\n' "${FAKE_SHA:-deadbeef}"; fi ;;
    esac
    ;;
  "pr edit")
    pr="$3"; shift 3
    while [ $# -gt 0 ]; do case "$1" in --body) printf '%s' "$2" >"$FAKE_DIR/edited-body-$pr"; shift 2 ;; *) shift ;; esac; done
    ;;
  "pr merge") : ;;
  "pr list") cat "$FAKE_DIR/list" ;;
  "api"*)
    ep="$op2"
    jqf=""; _prev=""
    for _a in "$@"; do
      if [ "$_prev" = "--jq" ]; then jqf="$_a"; fi
      _prev="$_a"
    done
    case "$ep" in
      repos/*/contents/.opencode-scope.json*)
        cref="${ep##*ref=}"; cref="${cref%%\&*}"
        if [ "$cref" = "nocfgsha" ]; then echo "gh: HTTP 404 Not Found (no config at ref)" >&2; exit 22; fi
        if [ "$cref" = "errsha" ]; then echo "gh: HTTP 500 Internal Server Error" >&2; exit 5; fi
        if [ -f "$FAKE_DIR/scope-$cref" ]; then scf="$FAKE_DIR/scope-$cref";
        elif [ -f "$FAKE_DIR/scope" ]; then scf="$FAKE_DIR/scope";
        else printf '{"designer":["design/**"],"tester":["tests/**"],"build_forbidden":[],"platform":true}' >"$FAKE_DIR/scope-default-tmp"; scf="$FAKE_DIR/scope-default-tmp"; fi
        base64 "$scf" | tr -d '\n'; printf '\n' ;;
      repos/*/pulls/*/files*)
        fpr="${ep##*/pulls/}"; fpr="${fpr%/files*}"; fpr="${fpr%%\?*}"
        if [ -f "$FAKE_DIR/filesjson-$fpr" ]; then
          if [ -n "$jqf" ]; then jq -r "$jqf" "$FAKE_DIR/filesjson-$fpr"; else jq -r '.[] | .filename, (.previous_filename // empty) | if test("\n|\r") then error("newline-or-cr-in-path") else . end' "$FAKE_DIR/filesjson-$fpr"; fi
        elif [ -f "$FAKE_DIR/filesfail-$fpr" ]; then
          echo "fake-gh: files api failure" >&2; exit 9
        elif [ -f "$FAKE_DIR/files-$fpr" ]; then
          cat "$FAKE_DIR/files-$fpr"
        else
          printf 'AGENTS.md\n'
        fi ;;
      repos/*/pulls/*)
        ppr="${ep##*/pulls/}"; ppr="${ppr%%\?*}"; ppr="${ppr%%/*}"
        if [ -f "$FAKE_DIR/sha-$ppr" ]; then cat "$FAKE_DIR/sha-$ppr"; else printf 'sha-%s\n' "$ppr"; fi ;;
      repos/*/git/trees/*)
        tsh="${ep##*/trees/}"; tsh="${tsh%%\?*}"
        case "$*" in
          *".truncated"*)
            if [ -f "$FAKE_DIR/trunc-$tsh" ]; then cat "$FAKE_DIR/trunc-$tsh"; else printf 'false\n'; fi ;;
          *)
            if [ -f "$FAKE_DIR/treejson-$tsh" ]; then
              if [ -n "$jqf" ]; then jq -r "$jqf" "$FAKE_DIR/treejson-$tsh"; else jq -r '.tree[] | if (.path | test("\n|\r")) then error("newline-or-cr-in-tree-path") else "\(.mode) \(.path)" end' "$FAKE_DIR/treejson-$tsh"; fi
            elif [ -f "$FAKE_DIR/tree-$tsh" ]; then cat "$FAKE_DIR/tree-$tsh"; else printf ''; fi ;;
        esac ;;
      repos/*/rulesets*)
        if [ -f "$FAKE_DIR/rulesets" ]; then cat "$FAKE_DIR/rulesets"; else printf '[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main","refs/heads/dev"],"exclude":[]}}}]'; fi ;;
      repos/*)
        if [ -f "$FAKE_DIR/defaultbranch-fail" ]; then echo "fake-gh: api failure" >&2; exit 9; fi
        if [ -f "$FAKE_DIR/defaultbranch" ]; then cat "$FAKE_DIR/defaultbranch"; else printf 'main\n'; fi ;;
      *) echo "fake-gh: unknown api $ep" >&2; exit 9 ;;
    esac
    ;;
  *) echo "fake-gh: unknown call $*" >&2; exit 9 ;;
esac
FAKE
chmod +x "$Tworking/fake-gh.sh"

export GH_AGENT="$Tworking/fake-gh.sh"
export ROLE_SCOPE_ALLOW_TESTS=1
export FAKE_DIR FAKE_LOG
# shellcheck disable=SC1091
source "$HERE/pr-merge.sh"
# shellcheck disable=SC1091
source "$HERE/check-pr-provenance.sh"
EXPECT_REVIEWER="opencode / $(review_field agent) / $(review_field model)"

# 0. footer_value_of reads only inside the ## Agents & models section (decoy above ignored).
BODY_DECOY='body
- Builder: opencode / build / decoy
- Ticket: decoy

## Agents & models

- Builder: opencode / build / real
- Ticket: t1
'
check "footer-parser-ignores-outside" "$(printf '%s' "$BODY_DECOY" | footer_value_of Builder)" "opencode / build / real"
check "footer-parser-ticket" "$(printf '%s' "$BODY_DECOY" | footer_value_of Ticket)" "t1"

GOOD_BODY='Fix things

---

## Agents & models

- Orchestrator: dsh / opencode-go/deepseek-v4.1-flash (high)
- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
GOOD_BODY="$(printf '%s' "$GOOD_BODY" | sed "s#- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5#- Reviewer: $EXPECT_REVIEWER#"; printf 'XEND')"
GOOD_BODY="${GOOD_BODY%XEND}"

# 1. pr-create fails closed without OPENCODE_AGENT.
set +e
out="$(env -u OPENCODE_AGENT OPENCODE_MODEL=opencode-go/m \
  bash "$HERE/pr-create.sh" --repo o/r --base dev --head opencode/t --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-missing-agent-refused" "$code" "64"
case "$out" in *"OPENCODE_AGENT"*OPENCODE_MODEL*) check "pr-create-missing-agent-names-both" "yes" "yes" ;; *) check "pr-create-missing-agent-names-both" "$out" "*OPENCODE_AGENT*OPENCODE_MODEL*" ;; esac

# 2. pr-create fails closed without OPENCODE_MODEL.
set +e
out="$(env -u OPENCODE_MODEL OPENCODE_AGENT=build \
  bash "$HERE/pr-create.sh" --repo o/r --base dev --head opencode/t --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-missing-model-refused" "$code" "64"

# 3. pr-create fails closed without either.
set +e
out="$(env -u OPENCODE_AGENT -u OPENCODE_MODEL \
  bash "$HERE/pr-create.sh" --repo o/r --base dev --head opencode/t --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-missing-both-refused" "$code" "64"

# 3b. pr-create fails closed when no ticket is resolvable (never stamps 'not recorded').
set +e
out="$(env -u OPENCODE_TICKET -u PR_TICKET OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  bash "$HERE/pr-create.sh" --repo o/r --base dev --head opencode/t --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-missing-ticket-refused" "$code" "64"
case "$out" in *OPENCODE_TICKET*) check "pr-create-missing-ticket-names-env" "yes" "yes" ;; *) check "pr-create-missing-ticket-names-env" "$out" "*OPENCODE_TICKET*" ;; esac

# Positive pr-create runs below stamp a ticket footer line (3b pins the
# fail-closed path); export one for the rest of this file.
export OPENCODE_TICKET=t1

# 4. pr-create passes the gate and stamps a lane-label builder via GH_AGENT.
cat >"$Tworking/fake-create.sh" <<'FAKEC'
#!/bin/sh
while [ $# -gt 0 ]; do case "$1" in --body) printf '%s' "$2" >"$CAPTURE_BODY"; shift 2 ;; *) shift ;; esac; done
printf 'https://github.com/o/r/pull/1\n'
FAKEC
chmod +x "$Tworking/fake-create.sh"
export CAPTURE_BODY="$Tworking/created-body.txt"
printf '{"designer":["design/**"],"tester":["tests/**"],"build_forbidden":[],"platform":true}\n' >"$Tworking/platform-scope.json"
# Fixture repo with origin/main so the platform mode diff does not depend on
# the host checkout's refs (shallow CI checkouts lack origin/<base>).
HERE_ABS="$(cd "$HERE" && pwd)"
Tgate="$(mktemp -d)"
git -c init.defaultBranch=main init -q "$Tgate"
git -C "$Tgate" config user.email "t@t.t"
git -C "$Tgate" config user.name "t"
git -C "$Tgate" config commit.gpgsign false
printf 'base\n' >"$Tgate/README.md"
git -C "$Tgate" add -A
git -C "$Tgate" commit -qm base
git -C "$Tgate" update-ref refs/remotes/origin/main HEAD
git -C "$Tgate" checkout -q -b opencode/t1
printf 'more\n' >>"$Tgate/README.md"
git -C "$Tgate" add -A
git -C "$Tgate" commit -qm change
set +e
out="$(cd "$Tgate" && env ROLE_SCOPE_CONFIG="$Tworking/platform-scope.json" OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor GH_AGENT="$Tworking/fake-create.sh" \
  bash "$HERE_ABS/pr-create.sh" --repo o/r --base main --head opencode/t1 --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-gate-passes" "$code" "0"
rm -rf "$Tgate"
case "$(cat "$Tworking/created-body.txt")" in
  *"Builder: opencode / build / opencode-go/muse-spark-1.3-contributor"*) check "pr-create-builder-lane-label" "yes" "yes" ;;
  *) check "pr-create-builder-lane-label" "$(cat "$Tworking/created-body.txt")" "*Builder: opencode / build / ...*" ;;
esac
if grep -q "orchestrator (platform change)" "$HERE/pr-create.sh"; then
  check "pr-create-no-fallback-label" "present" "absent"
else
  check "pr-create-no-fallback-label" "yes" "yes"
fi

# 4b. pr-create --builder-dsh / DSH_BUILDER_MODEL with temp git fixtures (no network).
PCREATE_ABS="$(cd "$HERE" && pwd)/pr-create.sh"
Trepo="$(mktemp -d)"
git -c init.defaultBranch=main init -q "$Trepo"
git -C "$Trepo" config user.email "t@t.t"
git -C "$Trepo" config user.name "t"
git -C "$Trepo" config commit.gpgsign false
printf 'base\n' >"$Trepo/AGENTS.md"
git -C "$Trepo" add -A
git -C "$Trepo" commit -qm base
git -C "$Trepo" update-ref refs/remotes/origin/main HEAD
git -C "$Trepo" checkout -q -b work-brain
printf 'more\n' >>"$Trepo/AGENTS.md"
mkdir -p "$Trepo/DECISIONS"
printf 'adr\n' >"$Trepo/DECISIONS/ADR-999.md"
git -C "$Trepo" add -A
git -C "$Trepo" commit -qm brain

# dsh + brain-only files passes without OPENCODE_AGENT/MODEL, stamps dsh builder.
export CAPTURE_BODY="$Trepo-created.txt"
set +e
out="$(cd "$Trepo" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-dsh-pass" "$code" "0"
case "$(cat "$Trepo-created.txt")" in
  *"Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash"*) check "pr-create-dsh-builder-label" "yes" "yes" ;;
  *) check "pr-create-dsh-builder-label" "$(cat "$Trepo-created.txt")" "*Builder: dsh / orchestrator / ...*" ;;
esac

# dsh + scripts/ file fails closed.
git -C "$Trepo" checkout -q -b work-scripts main
mkdir -p "$Trepo/scripts"
printf '#!/bin/sh\n' >"$Trepo/scripts/evil.sh"
git -C "$Trepo" add -A
git -C "$Trepo" commit -qm scripts-change
set +e
out="$(cd "$Trepo" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-scripts --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-dsh-scripts-refused" "$code" "1"
case "$out" in *"out-of-scope"*) check "pr-create-dsh-scripts-message" "yes" "yes" ;; *) check "pr-create-dsh-scripts-message" "$out" "*out-of-scope*" ;; esac

# dsh + INIT.md fails closed.
git -C "$Trepo" checkout -q -b work-init main
printf 'human\n' >"$Trepo/INIT.md"
git -C "$Trepo" add -A
git -C "$Trepo" commit -qm init-change
set +e
out="$(cd "$Trepo" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-init --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-dsh-init-refused" "$code" "1"

# dsh + empty model fails closed.
set +e
out="$(cd "$Trepo" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-dsh-empty-model-refused" "$code" "1"
case "$out" in *"model must be non-empty"*) check "pr-create-dsh-empty-model-message" "yes" "yes" ;; *) check "pr-create-dsh-empty-model-message" "$out" "*model must be non-empty*" ;; esac

# --builder-dsh flag path stamps the dsh builder even with opencode vars set.
export CAPTURE_BODY="$Trepo-created-flag.txt"
git -C "$Trepo" checkout -q work-brain
set +e
out="$(cd "$Trepo" && env OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y --builder-dsh "opencode-go/deepseek-v4.1-flash" 2>&1)"; code=$?
set -e
check "pr-create-dsh-flag-pass" "$code" "0"
case "$(cat "$Trepo-created-flag.txt")" in
  *"Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash"*) check "pr-create-dsh-flag-label" "yes" "yes" ;;
  *) check "pr-create-dsh-flag-label" "$(cat "$Trepo-created-flag.txt")" "*Builder: dsh / orchestrator / ...*" ;;
esac

# pre-existing dsh footer in the body is scope-checked too (opencode path, scripts change).
DSH_FOOTER_BODY='fix

---

## Agents & models

- Orchestrator: dsh / opencode-go/deepseek-v4.1-flash (high)
- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: none yet
- Ticket: not recorded
'
set +e
out="$(cd "$Trepo" && git checkout -q work-scripts && env OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-scripts --title x --body "$DSH_FOOTER_BODY" 2>&1)"; code=$?
set -e
check "pr-create-dsh-footer-scripts-refused" "$code" "1"
rm -rf "$Trepo"

# 5. builder_ok unit checks.
set +e
builder_ok "opencode / build / opencode-go/muse-spark-1.3-contributor"; c1=$?
builder_ok ""; c2=$?
builder_ok "opencode / build / unknown"; c3=$?
builder_ok "orchestrator (platform change) / dsh"; c4=$?
builder_ok "opencode / build"; c5=$?
builder_ok "opencode /  / m"; c6=$?
set -e
check "builder-ok-good" "$c1" "0"
check "builder-ok-empty" "$c2" "1"
check "builder-ok-unknown" "$c3" "1"
check "builder-ok-fallback-label" "$c4" "1"
check "builder-ok-no-model" "$c5" "1"
check "builder-ok-empty-agent" "$c6" "1"

# 5a. dsh builder form unit checks.
set +e
builder_is_dsh "dsh / orchestrator / opencode-go/deepseek-v4.1-flash"; d1=$?
builder_is_dsh "dsh / orchestrator / m (high)"; d2=$?
builder_is_dsh "dsh / orchestrator / "; d3=$?
builder_is_dsh "dsh / orchestrator /"; d4=$?
builder_is_dsh "dsh / orchestrator / unknown"; d5=$?
builder_is_dsh "dsh / orchestrator / none yet"; d6=$?
builder_is_dsh "orchestrator (platform change) / dsh"; d7=$?
builder_is_dsh "opencode / build / m"; d8=$?
builder_is_dsh ""; d9=$?
builder_ok "dsh / orchestrator / opencode-go/deepseek-v4.1-flash"; d10=$?
builder_ok "dsh / orchestrator / "; d11=$?
builder_ok "dsh / orchestrator / unknown"; d12=$?
set -e
check "dsh-form-good" "$d1" "0"
check "dsh-form-trailing-text" "$d2" "0"
check "dsh-form-empty-model" "$d3" "1"
check "dsh-form-no-model" "$d4" "1"
check "dsh-form-unknown-model" "$d5" "1"
check "dsh-form-none-yet-model" "$d6" "1"
check "dsh-form-old-fallback" "$d7" "1"
check "dsh-form-opencode" "$d8" "1"
check "dsh-form-empty" "$d9" "1"
check "builder-ok-dsh-good" "$d10" "0"
check "builder-ok-dsh-empty-model" "$d11" "1"
check "builder-ok-dsh-unknown-model" "$d12" "1"

# 5b. brain path allowlist unit checks.
set +e
p_pass=0; p_fail=0
p_check() { # <path> <want>: 0/1
  set +e
  brain_path_allowed "$1"; got=$?
  set -e
  if [ "$got" = "$2" ]; then p_pass=$((p_pass+1)); else p_fail=$((p_fail+1)); printf 'FAIL path %s got=%s want=%s\n' "$1" "$got" "$2"; fi
}
p_check "AGENTS.md" 0
p_check "README.md" 0
p_check "ORCHESTRATOR.md" 0
p_check "DECISIONS/ADR-001.md" 0
p_check "RUNBOOKS.md" 0
p_check "docs/RB-007.md" 1
p_check "HANDOFF/x.md" 0
p_check "INCIDENTS/i.md" 0
p_check ".agents/skills/foo/SKILL.md" 0
p_check ".agents/skills/a/b/c.md" 0
p_check "INIT.md" 1
p_check "TICKETS.md" 1
p_check "scripts/pr-create.sh" 1
p_check "opencode/models/build.json" 1
p_check "dsh/models/orchestrator.yml" 1
p_check "DECISIONS-evil/x.md" 1
p_check "DECISIONS-evil.md" 0
p_check "docs/foo.md" 1
p_check "foo.txt" 1
p_check "Makefile" 1
p_check "DECISIONS" 1
p_check ".agents/skills-evil/x.md" 1
p_check "a/b.md" 1
p_check "" 1
set -e
check "brain-path-allowlist" "$p_fail" "0"

# 5c. traversal bypass probes (reviewer exact set + variants).
set +e
t_fail=0
t_check() { # <path> <want>
  set +e
  brain_path_allowed "$1"; got=$?
  set -e
  if [ "$got" = "$2" ]; then :; else t_fail=$((t_fail+1)); printf 'FAIL traversal %s got=%s want=%s\n' "$1" "$got" "$2"; fi
}
t_check "DECISIONS/../scripts/evil.sh" 1
t_check "DECISIONS/a/../../scripts/x" 1
t_check ".agents/skills/../../scripts/x.sh" 1
t_check "RUNBOOKS.md/../opencode/models/build.json" 1
t_check "DECISIONSX/foo.md" 1
t_check "/AGENTS.md" 1
t_check "AGENTS.md/" 1
t_check "./AGENTS.md" 1
t_check "DECISIONS/./foo.md" 1
t_check "DECISIONS//foo.md" 1
t_check "DECISIONS/foo.md/" 1
t_check "../AGENTS.md" 1
t_check "DECISIONS/.." 1
t_check "DECISIONS/." 1
t_check "a/../../b.md" 1
t_check "DECISIONS\\foo.md" 1
t_check ".agents/skills\\evil.md" 1
set -e
check "brain-path-traversal" "$t_fail" "0"

# 5d. markdown-only + case-insensitive INIT/TICKETS.
set +e
m_fail=0
m_check() {
  set +e
  brain_path_allowed "$1"; got=$?
  set -e
  if [ "$got" = "$2" ]; then :; else m_fail=$((m_fail+1)); printf 'FAIL mdonly %s got=%s want=%s\n' "$1" "$got" "$2"; fi
}
m_check "DECISIONS/foo.txt" 1
m_check "HANDOFF/x.sh" 1
m_check "docs/RB-007.md" 1
m_check "HANDOFF/data.json" 1
m_check "INCIDENTS/i.txt" 1
m_check ".agents/skills/foo.py" 1
m_check ".agents/skills/a/b.txt" 1
m_check "AGENTS.txt" 1
m_check "init.md" 1
m_check "Init.md" 1
m_check "INIT.MD" 1
m_check "tickets.md" 1
m_check "TICKETS.MD" 1
m_check "Tickets.md" 1
m_check "DECISIONS/ADR-1.md" 0
m_check "AGENTS.md" 0
set -e
check "brain-path-mdonly" "$m_fail" "0"

# 5e. whitespace-only dsh model is refused (nit 10).
set +e
builder_is_dsh "dsh / orchestrator /  "; w1=$?
builder_is_dsh "dsh / orchestrator / 	"; w2=$?
set -e
check "dsh-form-whitespace-refused" "$w1" "1"
check "dsh-form-tab-refused" "$w2" "1"

# 5f. brain_scope_offenders never trips set -e: always exits 0, prints offenders.
set +e
_off_out="$(printf 'AGENTS.md\nscripts/evil.sh\n' | brain_scope_offenders)"; _off_rc=$?
set -e
check "scope-offenders-rc0" "$_off_rc" "0"
case "$_off_out" in *"scripts/evil.sh"*) check "scope-offenders-prints" "yes" "yes" ;; *) check "scope-offenders-prints" "$_off_out" "*scripts/evil.sh*" ;; esac
case "$_off_out" in *"AGENTS.md"*) check "scope-offenders-hides-allowed" "leaked" "hidden" ;; *) check "scope-offenders-hides-allowed" "yes" "yes" ;; esac

# Merge fixtures: dispatch log with build + review rows for ticket t1.
# Required so the default reviewer stamp has evidence (lane review).
Tstate="$(mktemp -d)"
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n1700000000\t2026-01-01T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\tbuild\t\n1700000001\t2026-01-01T00:00:01Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\tt1\treview\t\n1700000003\t2026-01-01T00:00:03Z\tdesigner\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\tdesign\t\n1700000004\t2026-01-01T00:00:04Z\ttester\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\ttest\t\n1700000005\t2026-01-01T00:00:05Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\tt1\tresearch\t\n1700000006\t2026-01-01T00:00:06Z\tdesigner\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttdes1\tdesign\t\n1700000007\t2026-01-01T00:00:07Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttbuild3\tbuild\t\n1700000008\t2026-01-01T00:00:08Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttaudit1\tresearch\t\n1700000010\t2026-01-01T00:00:10Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttrevf1\tbuild\t\n1700000011\t2026-01-01T00:00:11Z\treview-fallback\tplan\tnvidia/minimaxai/minimax-m3.1-flash\tthinking\ttrevf1\treview\t\n' >"$Tstate/dispatch-log.tsv"
export OPENCODE_EXEC_STATE="$Tstate"

# G1 fixtures (additive): detail-fetch head defaults to constant "deadbeef";
# sha-15/sha-19 give cases 10/11d distinct heads so their outcome rows can
# carry the model those pre-G1 cases already expected. Outcome rows bind
# ticket+head -> stamped reviewer model (default lane model unless noted).
printf 'customsha15\n' >"$FAKE_DIR/sha-15"
printf 'musesha19\n' >"$FAKE_DIR/sha-19"
printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\n' >"$Tstate/review-outcomes.tsv"
printf '1700000020\t2026-01-01T00:00:20Z\tt1\tdeadbeef\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700000021\t2026-01-01T00:00:21Z\tt1\tcustomsha15\tok\tcustom/m\treview\n' >>"$Tstate/review-outcomes.tsv"
printf '1700000022\t2026-01-01T00:00:22Z\tt1\tmusesha19\tok\topencode-go/muse-other\treview\n' >>"$Tstate/review-outcomes.tsv"
printf '1700000023\t2026-01-01T00:00:23Z\tt1\tmatchsha34\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700000024\t2026-01-01T00:00:24Z\tt1\tshaok74\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700000025\t2026-01-01T00:00:25Z\tt1\tmatchsha78\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700000026\t2026-01-01T00:00:26Z\ttrevf1\tdeadbeef\tok\tnvidia/minimaxai/minimax-m3.1-flash\treview-fallback\n' >>"$Tstate/review-outcomes.tsv"
printf '1700000027\t2026-01-01T00:00:27Z\ttdsh1\tdeadbeef\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
# C4 fixtures (sonnet-audit-2 P2-4): builder-model resolver evidence.
# pr-gate resolves repo keys from PR_GATE_WORKSPACE_CONF service rows;
# point it at a fixture conf with one o/r row (svc-a). The named-checks
# key stays empty in the fixture conf (legacy any-green, as shipped).
printf 'svc-a|https://github.com/o/r.git\n# PR_MERGE_REQUIRED_CHECKS=\n' >"$Tworking/c4-workspace.conf"
export PR_GATE_WORKSPACE_CONF="$Tworking/c4-workspace.conf"
# Extend the 9-col dispatch-log seed rows to the real 12-col shape
# (col10 repo key svc-a, col11 abs dir, col12 risk) for resolver matches.
_svc_abs="$(cd "$HERE/.." && pwd -P)/svc-a"
sed -i '2,$s|$|\tsvc-a\t'"$_svc_abs"'\t-|' "$Tstate/dispatch-log.tsv"
# Outcomes head-join rows: rc=0 rows for every head the existing merge
# cases use (default deadbeef + sha-<pr> fixture heads), ts after the
# seed log rows.
printf 'ts_epoch\tts_iso\tticket\tlane\trepo\trc\thead_sha\n' >"$Tstate/dispatch-outcomes.tsv"
_c4_ts=1700001000
for _c4_head in deadbeef dshmerge1 cafef00d dshnorow1 ok74sha customsha15 musesha19 matchsha34 shaok74 matchsha78 shasym72 shasub73 shap86 shap87 shap142 shap147 shap153 shap154 shap156 shap157 shap158 shap159 mismatch305; do
  for _c4_tl in t1:build t1:designer t1:tester trevf1:build tdes1:designer tdes1:build tbuild3:build t-asrun9:build; do
    printf '%s\t2026-01-01T00:16:40Z\t%s\t%s\tsvc-a\t0\t%s\n' "$_c4_ts" "${_c4_tl%%:*}" "${_c4_tl##*:}" "$_c4_head" >>"$Tstate/dispatch-outcomes.tsv"
    _c4_ts=$((_c4_ts + 1))
  done
done
# S3 as-run sidecar mirrors: ok rows for every ok outcome above so the
# stamp stays plain (configured == as-run); absent sidecar would stamp
# '(unverified)' under the new pr-merge semantics. Sidecar columns:
# ts_epoch ticket repo head_sha configured as_run verdict (no ts_iso).
printf 'ts_epoch\tticket\trepo\thead_sha\tconfigured\tas_run\tverdict\n' >"$Tstate/review-model-checks.tsv"
printf '1700000030\tt1\to/r\tdeadbeef\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
printf '1700000031\tt1\to/r\tcustomsha15\tcustom/m\tcustom/m\tok\n' >>"$Tstate/review-model-checks.tsv"
printf '1700000032\tt1\to/r\tmusesha19\topencode-go/muse-other\topencode-go/muse-other\tok\n' >>"$Tstate/review-model-checks.tsv"
printf '1700000033\tt1\to/r\tmatchsha34\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
printf '1700000034\tt1\to/r\tshaok74\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
printf '1700000035\tt1\to/r\tmatchsha78\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
printf '1700000036\ttrevf1\to/r\tdeadbeef\tnvidia/minimaxai/minimax-m3.1-flash\tnvidia/minimaxai/minimax-m3.1-flash\tok\n' >>"$Tstate/review-model-checks.tsv"
printf '1700000037\ttdsh1\to/r\tdeadbeef\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"

# 6. pr-merge refuses a body without the footer (no edit, no merge).
printf 'just a title, no footer' >"$FAKE_DIR/body-11"
printf 'dev' >"$FAKE_DIR/base-11"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 11 2>&1)"; code=$?
set -e
check "merge-footer-missing-refused" "$code" "1"
case "$out" in *"## Agents & models"*) check "merge-footer-missing-message" "yes" "yes" ;; *) check "merge-footer-missing-message" "$out" "*## Agents & models*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-footer-missing-no-merge" "merged" "not-merged"; else check "merge-footer-missing-no-merge" "yes" "yes"; fi

# 7. pr-merge refuses the old fallback builder label.
NOFB='body

## Agents & models

- Builder: orchestrator (platform change) / dsh
- Reviewer: none yet
- Ticket: t1
'
printf '%s' "$NOFB" >"$FAKE_DIR/body-12"
printf 'dev' >"$FAKE_DIR/base-12"
set +e
main_pr_merge o/r 12 >/dev/null 2>&1; code=$?
set -e
check "merge-fallback-builder-refused" "$code" "1"

# 8. pr-merge refuses a production base (exit 64), never edits or merges.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-13"
printf 'production' >"$FAKE_DIR/base-13"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 13 2>&1)"; code=$?
set -e
check "merge-production-base-refused" "$code" "64"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-production-base-no-merge" "merged" "not-merged"; else check "merge-production-base-no-merge" "yes" "yes"; fi
if grep -q "pr edit" "$FAKE_LOG"; then check "merge-production-base-no-edit" "edited" "not-edited"; else check "merge-production-base-no-edit" "yes" "yes"; fi

# 8b. pr-merge refuses a non-dev base by default (exit 64), allows when configured.
# (S6: main is the detected default; dev-only ruleset keeps this refusal
# at the ruleset gate — remove the fixture after so default covering applies.)
printf '[{"name":"protect-dev","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/dev"],"exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-14"
printf 'main' >"$FAKE_DIR/base-14"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 14 2>&1)"; code=$?
set -e
check "merge-non-dev-base-refused" "$code" "64"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-non-dev-base-no-merge" "merged" "not-merged"; else check "merge-non-dev-base-no-merge" "yes" "yes"; fi
rm -f "$FAKE_DIR/rulesets"

# 9. pr-merge stamps the default reviewer, merges, prints the merge commit.
NONE_YET='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: t1
'
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-14"
printf 'dev' >"$FAKE_DIR/base-14"
: >"$FAKE_LOG"
export FAKE_SHA="cafef00d"
set +e
out="$(main_pr_merge o/r 14 2>&1)"; code=$?
set -e
check "merge-reviewer-stamped" "$code" "0"
check "merge-commit-printed" "$out" "cafef00d"
# EXPECT_REVIEWER derived above from opencode/models/review.json
case "$(cat "$FAKE_DIR/edited-body-14")" in
  *"Reviewer: $EXPECT_REVIEWER"*) check "merge-reviewer-replaced" "yes" "yes" ;;
  *) check "merge-reviewer-replaced" "$(cat "$FAKE_DIR/edited-body-14")" "*Reviewer: $EXPECT_REVIEWER*" ;;
esac
case "$(cat "$FAKE_DIR/edited-body-14")" in
  *"none yet"*) check "merge-reviewer-none-gone" "still-none-yet" "replaced" ;;
  *) check "merge-reviewer-none-gone" "yes" "yes" ;;
esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-called" "yes" "yes"; else check "merge-called" "missing" "pr merge"; fi
# G1 fix: exactly ONE `pr view` before the merge (the shared detail fetch);
# the post-merge mergeCommit `pr view` is after the `pr merge` log line.
_pre_merge_views="$(awk '/^pr merge /{exit} /^pr view /{c++} END{print c+0}' "$FAKE_LOG")"
check "merge-one-pr-view-before-merge" "$_pre_merge_views" "1"

# 9b. PR_MERGE_ALLOWED_BASES allows a configured non-dev base.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-16"
printf 'main' >"$FAKE_DIR/base-16"
: >"$FAKE_LOG"
set +e
out="$(PR_MERGE_ALLOWED_BASES=main main_pr_merge o/r 16 2>&1)"; code=$?
set -e
check "merge-configured-base-allowed" "$code" "0"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-configured-base-merged" "yes" "yes"; else check "merge-configured-base-merged" "missing" "pr merge"; fi

# 10. pr-merge honours --reviewer-agent/--reviewer-model overrides (t1 has
# build + review dispatch rows, so evidence passes; agent must be plan).
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-15"
printf 'dev' >"$FAKE_DIR/base-15"
set +e
main_pr_merge o/r 15 --reviewer-agent plan --reviewer-model custom/m >/dev/null 2>&1; code=$?
set -e
check "merge-reviewer-override-exit" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-15")" in
  *"Reviewer: opencode / plan / custom/m"*) check "merge-reviewer-override" "yes" "yes" ;;
  *) check "merge-reviewer-override" "$(cat "$FAKE_DIR/edited-body-15")" "*Reviewer: opencode / plan / custom/m*" ;;
esac

# 10b. Explicit reviewer flags never substitute for review evidence: ticket
# tdes1 has no review-lane row, so the override merge must refuse.
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: tbuild3
' >"$FAKE_DIR/body-29"
printf 'dev' >"$FAKE_DIR/base-29"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 29 --reviewer-agent plan --reviewer-model custom/m 2>&1)"; code=$?
set -e
check "merge-explicit-no-evidence-refused" "$code" "1"
case "$out" in *"review evidence"*) check "merge-explicit-no-evidence-message" "yes" "yes" ;; *) check "merge-explicit-no-evidence-message" "$out" "*review evidence*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-explicit-no-evidence-no-merge" "merged" "not-merged"; else check "merge-explicit-no-evidence-no-merge" "yes" "yes"; fi

# 10c. Non-plan reviewer agent refused even with evidence present (t1).
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-30"
printf 'dev' >"$FAKE_DIR/base-30"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 30 --reviewer-agent build --reviewer-model custom/m 2>&1)"; code=$?
set -e
check "merge-nonplan-agent-refused" "$code" "1"
case "$out" in *"must be 'plan'"*) check "merge-nonplan-agent-message" "yes" "yes" ;; *) check "merge-nonplan-agent-message" "$out" "*must be 'plan'*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-nonplan-no-merge" "merged" "not-merged"; else check "merge-nonplan-no-merge" "yes" "yes"; fi

# 10d. Role build with only an audits-lane row refused (build-lane gate).
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: taudit1
' >"$FAKE_DIR/body-33"
printf 'dev' >"$FAKE_DIR/base-33"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 33 2>&1)"; code=$?
set -e
check "merge-build-audits-only-refused" "$code" "1"
case "$out" in *"no build-lane dispatch"*) check "merge-build-audits-only-message" "yes" "yes" ;; *) check "merge-build-audits-only-message" "$out" "*no build-lane dispatch*" ;; esac

# 10d2. review-fallback row counts as review evidence (chain rung): ticket
# trevf1 has build + review-fallback rows and NO review row; merge with the
# fallback reviewer named explicitly succeeds and stamps that reviewer.
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: trevf1
' >"$FAKE_DIR/body-35"
printf 'dev' >"$FAKE_DIR/base-35"
: >"$FAKE_LOG"
set +e
main_pr_merge o/r 35 --reviewer-agent plan --reviewer-model nvidia/minimaxai/minimax-m3.1-flash >/dev/null 2>&1; code=$?
set -e
check "merge-review-fallback-evidence" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-35")" in
  *"Reviewer: opencode / plan / nvidia/minimaxai/minimax-m3.1-flash"*) check "merge-review-fallback-stamp" "yes" "yes" ;;
  *) check "merge-review-fallback-stamp" "$(cat "$FAKE_DIR/edited-body-35")" "*nvidia/minimaxai/minimax-m3.1-flash*" ;;
esac

# 10e. --expect-head pins the scanned head: mismatch refuses, match merges.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-34"
printf 'dev' >"$FAKE_DIR/base-34"
printf 'matchsha34' >"$FAKE_DIR/sha-34"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 34 --expect-head wrongsha 2>&1)"; code=$?
set -e
check "merge-expect-head-mismatch-refused" "$code" "1"
case "$out" in *"head moved"*) check "merge-expect-head-mismatch-message" "yes" "yes" ;; *) check "merge-expect-head-mismatch-message" "$out" "*head moved*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-expect-head-mismatch-no-merge" "merged" "not-merged"; else check "merge-expect-head-mismatch-no-merge" "yes" "yes"; fi
set +e
out="$(main_pr_merge o/r 34 --expect-head matchsha34 2>&1)"; code=$?
set -e
check "merge-expect-head-match-ok" "$code" "0"

# 11. pr-merge is idempotent when the reviewer is already correct.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-16"
printf 'dev' >"$FAKE_DIR/base-16"
: >"$FAKE_LOG"
set +e
main_pr_merge o/r 16 >/dev/null 2>&1; code=$?
set -e
check "merge-idempotent-exit" "$code" "0"
if grep -q "pr edit" "$FAKE_LOG"; then check "merge-idempotent-no-edit" "edited" "not-edited"; else check "merge-idempotent-no-edit" "yes" "yes"; fi

# 11a. only the Reviewer line changes (rest of body identical).
ORIG_NOREV="$(printf '%s' "$NONE_YET" | grep -v '^- Reviewer:')"
EDIT_NOREV="$(grep -v '^- Reviewer:' "$FAKE_DIR/edited-body-14")"
check "merge-only-reviewer-changed" "$EDIT_NOREV" "$ORIG_NOREV"

# 11b. footer without a Reviewer line: merge refused (no append outside footer).
NOREV='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Ticket: t1
'
printf '%s' "$NOREV" >"$FAKE_DIR/body-17"
printf 'dev' >"$FAKE_DIR/base-17"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 17 2>&1)"; code=$?
set -e
check "merge-no-footer-reviewer-refused" "$code" "1"
case "$out" in *"no Reviewer line"*) check "merge-no-footer-reviewer-message" "yes" "yes" ;; *) check "merge-no-footer-reviewer-message" "$out" "*no Reviewer line*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-no-footer-reviewer-no-merge" "merged" "not-merged"; else check "merge-no-footer-reviewer-no-merge" "yes" "yes"; fi
if grep -q "pr edit" "$FAKE_LOG"; then check "merge-no-footer-reviewer-no-edit" "edited" "not-edited"; else check "merge-no-footer-reviewer-no-edit" "yes" "yes"; fi

# 11b2. earlier notes '- Reviewer:' bullet untouched; footer line replaced.
NOTESREV='body
- Reviewer: forged-notes-value

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: t1
'
printf '%s' "$NOTESREV" >"$FAKE_DIR/body-162"
printf 'dev' >"$FAKE_DIR/base-162"
: >"$FAKE_LOG"
set +e
main_pr_merge o/r 162 >/dev/null 2>&1; code=$?
set -e
check "merge-notes-reviewer-exit" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-162")" in
  *"- Reviewer: forged-notes-value"*) check "merge-notes-reviewer-untouched" "yes" "yes" ;;
  *) check "merge-notes-reviewer-untouched" "$(cat "$FAKE_DIR/edited-body-162")" "*forged-notes-value*" ;;
esac
# Footer (after the Agents & models heading) carries the stamped reviewer.
_foot="$(sed -n '/^## Agents & models/,$p' "$FAKE_DIR/edited-body-162")"
case "$_foot" in
  *"Reviewer: $EXPECT_REVIEWER"*) check "merge-footer-reviewer-stamped" "yes" "yes" ;;
  *) check "merge-footer-reviewer-stamped" "$_foot" "*Reviewer: $EXPECT_REVIEWER*" ;;
esac
case "$_foot" in
  *"none yet"*) check "merge-footer-reviewer-none-gone" "still-none-yet" "replaced" ;;
  *) check "merge-footer-reviewer-none-gone" "yes" "yes" ;;
esac

# 11c. default reviewer stamp refused without review evidence.
NOEVID='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: tdes1
'
printf '%s' "$NOEVID" >"$FAKE_DIR/body-18"
printf 'dev' >"$FAKE_DIR/base-18"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 18 2>&1)"; code=$?
set -e
check "merge-no-evidence-refused" "$code" "1"
case "$out" in *"review evidence"*|*"dispatch-log"*) check "merge-no-evidence-message" "yes" "yes" ;; *) check "merge-no-evidence-message" "$out" "*review evidence*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-no-evidence-no-merge" "merged" "not-merged"; else check "merge-no-evidence-no-merge" "yes" "yes"; fi

# 11d. reviewer family must differ from builder family (ADR-005).
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-19"
printf 'dev' >"$FAKE_DIR/base-19"
set +e
out="$(main_pr_merge o/r 19 --reviewer-agent plan --reviewer-model opencode-go/muse-other 2>&1)"; code=$?
set -e
check "merge-same-family-refused" "$code" "1"
case "$out" in *"must differ"*|"ADR-005"*) check "merge-same-family-message" "yes" "yes" ;; *) check "merge-same-family-message" "$out" "*must differ*" ;; esac

# 11e. pr-merge with a dsh/orchestrator builder: brain-only files merge.
DSHB_GOOD='body

## Agents & models

- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-51"
printf 'dev' >"$FAKE_DIR/base-51"
printf 'AGENTS.md\nDECISIONS/ADR-1.md\n' >"$FAKE_DIR/files-51"
: >"$FAKE_LOG"
export FAKE_SHA="dshmerge1"
set +e
out="$(main_pr_merge o/r 51 2>&1)"; code=$?
set -e
check "merge-dsh-brain-only" "$code" "0"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-brain-only-merged" "yes" "yes"; else check "merge-dsh-brain-only-merged" "missing" "pr merge"; fi

# 11e2. dsh builder + ticket with NO build row (review row only) merges:
# the lane-row requirement is executor-only; path-scope + ticket-in-log
# gate dsh brain PRs. (tdsh1 row appended here; audit 15a2 reuses it.)
printf '1700000009\t2026-01-01T00:00:09Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\ttdsh1\treview\t\n' >>"$Tstate/dispatch-log.tsv"
printf '%s' 'body

## Agents & models

- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: none yet
- Ticket: tdsh1
' >"$FAKE_DIR/body-65"
printf 'dev' >"$FAKE_DIR/base-65"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-65"
: >"$FAKE_LOG"
export FAKE_SHA="dshnorow1"
set +e
out="$(main_pr_merge o/r 65 2>&1)"; code=$?
set -e
check "merge-dsh-no-build-row" "$code" "0"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-no-build-row-merged" "yes" "yes"; else check "merge-dsh-no-build-row-merged" "missing" "pr merge"; fi

# 11f. pr-merge with a dsh builder + scripts/ file refuses, never merges.
DSHB_NONE='body

## Agents & models

- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: none yet
- Ticket: t1
'
printf '%s' "$DSHB_NONE" >"$FAKE_DIR/body-52"
printf 'dev' >"$FAKE_DIR/base-52"
printf 'AGENTS.md\nscripts/evil.sh\n' >"$FAKE_DIR/files-52"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 52 2>&1)"; code=$?
set -e
check "merge-dsh-scripts-refused" "$code" "1"
case "$out" in *"out-of-scope"*) check "merge-dsh-scripts-message" "yes" "yes" ;; *) check "merge-dsh-scripts-message" "$out" "*out-of-scope*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-scripts-no-merge" "merged" "not-merged"; else check "merge-dsh-scripts-no-merge" "yes" "yes"; fi

# 11g. pr-merge with a dsh builder + opencode/models/ file refuses.
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-55"
printf 'dev' >"$FAKE_DIR/base-55"
printf 'AGENTS.md\nopencode/models/build.json\n' >"$FAKE_DIR/files-55"
: >"$FAKE_LOG"
set +e
main_pr_merge o/r 55 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-models-refused" "$code" "1"
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-models-no-merge" "merged" "not-merged"; else check "merge-dsh-models-no-merge" "yes" "yes"; fi

# 11h. pr-merge with a dsh builder + prefix-trick path refuses.
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-56"
printf 'dev' >"$FAKE_DIR/base-56"
printf 'DECISIONS-evil/x.md\n' >"$FAKE_DIR/files-56"
set +e
main_pr_merge o/r 56 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-prefix-trick-refused" "$code" "1"

# 11i. pr-merge with a dsh builder fails closed when the file list cannot be fetched.
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-53"
printf 'dev' >"$FAKE_DIR/base-53"
rm -f "$FAKE_DIR/files-53"; : >"$FAKE_DIR/filesfail-53"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 53 2>&1)"; code=$?
set -e
check "merge-dsh-api-fail-refused" "$code" "1"
case "$out" in *"cannot list changed files"*) check "merge-dsh-api-fail-message" "yes" "yes" ;; *) check "merge-dsh-api-fail-message" "$out" "*cannot list changed files*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-api-fail-no-merge" "merged" "not-merged"; else check "merge-dsh-api-fail-no-merge" "yes" "yes"; fi

# 11j. pr-merge with an empty-model dsh builder refuses as bad builder.
DSHB_EMPTY='body

## Agents & models

- Builder: dsh / orchestrator /
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
printf '%s' "$DSHB_EMPTY" >"$FAKE_DIR/body-54"
printf 'dev' >"$FAKE_DIR/base-54"
set +e
main_pr_merge o/r 54 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-empty-model-refused" "$code" "1"

# 11k. rename bypass: new AGENTS.md (allowed) + old scripts/evil.sh must refuse.
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-57"
printf 'dev' >"$FAKE_DIR/base-57"
printf 'AGENTS.md\nscripts/evil.sh\n' >"$FAKE_DIR/files-57"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 57 2>&1)"; code=$?
set -e
check "merge-dsh-rename-old-refused" "$code" "1"
case "$out" in *"out-of-scope"*scripts/evil.sh*) check "merge-dsh-rename-old-message" "yes" "yes" ;; *) check "merge-dsh-rename-old-message" "$out" "*out-of-scope*scripts/evil.sh*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-rename-old-no-merge" "merged" "not-merged"; else check "merge-dsh-rename-old-no-merge" "yes" "yes"; fi

# 11k2. rename via JSON fixture: previous_filename scripts/evil.sh is extracted.
cat >"$FAKE_DIR/filesjson-58" <<'JSON'
[{"filename":"AGENTS.md","status":"renamed","previous_filename":"scripts/evil.sh"}]
JSON
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-58"
printf 'dev' >"$FAKE_DIR/base-58"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 58 2>&1)"; code=$?
set -e
check "merge-dsh-rename-json-refused" "$code" "1"
case "$out" in *"out-of-scope"*) check "merge-dsh-rename-json-message" "yes" "yes" ;; *) check "merge-dsh-rename-json-message" "$out" "*out-of-scope*" ;; esac

# 11k3. copy bypass: new DECISIONS/a.md + source scripts/evil.sh must refuse.
cat >"$FAKE_DIR/filesjson-59" <<'JSON'
[{"filename":"DECISIONS/a.md","status":"copied","previous_filename":"scripts/evil.sh"}]
JSON
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-59"
printf 'dev' >"$FAKE_DIR/base-59"
set +e
main_pr_merge o/r 59 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-copy-src-refused" "$code" "1"

# 11k4. removed out-of-scope path must refuse (filename is the removed path).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-60"
printf 'dev' >"$FAKE_DIR/base-60"
printf 'scripts/evil.sh\n' >"$FAKE_DIR/files-60"
set +e
main_pr_merge o/r 60 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-removed-refused" "$code" "1"

# 11l. empty file list fails closed (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-70"
printf 'dev' >"$FAKE_DIR/base-70"
: >"$FAKE_DIR/files-70"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 70 2>&1)"; code=$?
set -e
check "merge-dsh-empty-list-refused" "$code" "1"
case "$out" in *"empty file list"*) check "merge-dsh-empty-list-message" "yes" "yes" ;; *) check "merge-dsh-empty-list-message" "$out" "*empty file list*" ;; esac

# 11m. truncated file list (>=3000) fails closed (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-71"
printf 'dev' >"$FAKE_DIR/base-71"
awk 'BEGIN{for(i=0;i<3000;i++)print "AGENTS.md"}' >"$FAKE_DIR/files-71"
set +e
out="$(main_pr_merge o/r 71 2>&1)"; code=$?
set -e
check "merge-dsh-truncated-refused" "$code" "1"
case "$out" in *"truncated"*) check "merge-dsh-truncated-message" "yes" "yes" ;; *) check "merge-dsh-truncated-message" "$out" "*truncated*" ;; esac

# 11n. symlink (120000) at an allowlisted path is refused (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-72"
printf 'dev' >"$FAKE_DIR/base-72"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-72"
printf 'shasym72\n' >"$FAKE_DIR/sha-72"
printf '120000 AGENTS.md\n' >"$FAKE_DIR/tree-shasym72"
printf 'false\n' >"$FAKE_DIR/trunc-shasym72"
set +e
out="$(main_pr_merge o/r 72 2>&1)"; code=$?
set -e
check "merge-dsh-symlink-refused" "$code" "1"
case "$out" in *"non-regular"*) check "merge-dsh-symlink-message" "yes" "yes" ;; *) check "merge-dsh-symlink-message" "$out" "*non-regular*" ;; esac

# 11o. submodule (160000) at an allowlisted path is refused (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-73"
printf 'dev' >"$FAKE_DIR/base-73"
printf 'DECISIONS/a.md\n' >"$FAKE_DIR/files-73"
printf 'shasub73\n' >"$FAKE_DIR/sha-73"
printf '160000 DECISIONS/a.md\n' >"$FAKE_DIR/tree-shasub73"
printf 'false\n' >"$FAKE_DIR/trunc-shasub73"
set +e
main_pr_merge o/r 73 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-gitlink-refused" "$code" "1"

# 11p. regular modes (100644/100755) pass (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-74"
printf 'dev' >"$FAKE_DIR/base-74"
printf 'AGENTS.md\nDECISIONS/a.md\n' >"$FAKE_DIR/files-74"
printf 'shaok74\n' >"$FAKE_DIR/sha-74"
printf '100644 AGENTS.md\n100755 DECISIONS/a.md\n' >"$FAKE_DIR/tree-shaok74"
printf 'false\n' >"$FAKE_DIR/trunc-shaok74"
: >"$FAKE_LOG"
export FAKE_SHA="ok74sha"
set +e
out="$(main_pr_merge o/r 74 2>&1)"; code=$?
set -e
check "merge-dsh-regular-modes-pass" "$code" "0"
export FAKE_SHA="dshmerge1"

# 11q. non-.md under an allowed dir is refused (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-75"
printf 'dev' >"$FAKE_DIR/base-75"
printf 'DECISIONS/notes.txt\n' >"$FAKE_DIR/files-75"
set +e
main_pr_merge o/r 75 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-nondotmd-refused" "$code" "1"

# 11r. case-variant INIT/TICKETS refused (merge).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-76"
printf 'dev' >"$FAKE_DIR/base-76"
printf 'init.md\n' >"$FAKE_DIR/files-76"
set +e
main_pr_merge o/r 76 >/dev/null 2>&1; code=$?
set -e
check "merge-dsh-init-case-refused" "$code" "1"

# 11s. traversal probe refused with message even under set -e (message always prints).
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-77"
printf 'dev' >"$FAKE_DIR/base-77"
printf 'DECISIONS/../scripts/evil.sh\n' >"$FAKE_DIR/files-77"
set +e
out="$(set -e; main_pr_merge o/r 77 2>&1)"; code=$?
set -e
check "merge-dsh-traversal-refused" "$code" "1"
case "$out" in *"out-of-scope"*evil.sh*) check "merge-dsh-traversal-message" "yes" "yes" ;; *) check "merge-dsh-traversal-message" "$out" "*out-of-scope*evil.sh*" ;; esac

# 11t. pr-merge passes --match-head-commit with the reviewed SHA.
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-78"
printf 'dev' >"$FAKE_DIR/base-78"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-78"
printf 'matchsha78\n' >"$FAKE_DIR/sha-78"
: >"$FAKE_LOG"
export FAKE_SHA="matchsha78"
set +e
main_pr_merge o/r 78 >/dev/null 2>&1; code=$?
set -e
check "merge-match-head-exit" "$code" "0"
if grep -q -- "--match-head-commit matchsha78" "$FAKE_LOG"; then check "merge-match-head-commit" "yes" "yes"; else check "merge-match-head-commit" "$(cat "$FAKE_LOG")" "*--match-head-commit matchsha78*"; fi
export FAKE_SHA="dshmerge1"

# 11u. pr-create arg parsing: missing value exits 64 (no loop/break silently).
set +e
bash "$HERE/pr-create.sh" --repo o/r --base dev --head h --title t --body b --reviewer >/dev/null 2>&1; c1=$?
bash "$HERE/pr-create.sh" --repo o/r --base dev --head h --title t --body b --builder-dsh >/dev/null 2>&1; c2=$?
bash "$HERE/pr-create.sh" --repo >/dev/null 2>&1; c3=$?
set -e
check "pr-create-missing-reviewer-value" "$c1" "64"
check "pr-create-missing-builderdsh-value" "$c2" "64"
check "pr-create-missing-repo-value" "$c3" "64"

# Provenance fixtures: ensure dispatch log has ticket t1 (build + review).
printf 'ts_epoch\tts_iso\tlane\tagent\tmodel\tvariant\tticket\ttask_class\treason\n1700000000\t2026-01-01T00:00:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\tbuild\t\n1700000001\t2026-01-01T00:00:01Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\tt1\treview\t\n1700000003\t2026-01-01T00:00:03Z\tdesigner\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\tdesign\t\n1700000004\t2026-01-01T00:00:04Z\ttester\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt1\ttest\t\n1700000005\t2026-01-01T00:00:05Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\tt1\tresearch\t\n1700000006\t2026-01-01T00:00:06Z\tdesigner\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttdes1\tdesign\t\n1700000007\t2026-01-01T00:00:07Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttbuild3\tbuild\t\n1700000008\t2026-01-01T00:00:08Z\taudits\tplan\topencode-go/muse-ember-1.1\thigh\ttaudit1\tresearch\t\n' >"$Tstate/dispatch-log.tsv"
# C4: re-extend rows after this reseed (see seed block).
sed -i '2,$s|$|\tsvc-a\t'"$_svc_abs"'\t-|' "$Tstate/dispatch-log.tsv"
# tdes1 also carries a review row so designer provenance passes the review-evidence gate.
printf '1700000012\t2026-01-01T00:00:12Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\ttdes1\treview\t\n' >>"$Tstate/dispatch-log.tsv"
export OPENCODE_EXEC_STATE="$Tstate"

# 12. provenance passes on a clean footer.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-21"
set +e
out="$(main_check_provenance o/r 21 2>&1)"; code=$?
set -e
check "provenance-pass" "$code" "0"

# 13. provenance fails on reviewer-none + unknown ticket.
BADB='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: nope-missing
'
printf '%s' "$BADB" >"$FAKE_DIR/body-22"
set +e
out="$(main_check_provenance o/r 22 2>&1)"; code=$?
set -e
check "provenance-fail" "$code" "1"
case "$out" in *"reviewer-none"*) check "provenance-fail-reviewer-line" "yes" "yes" ;; *) check "provenance-fail-reviewer-line" "$out" "*reviewer-none*" ;; esac
case "$out" in *"unknown-ticket"*) check "provenance-fail-ticket-line" "yes" "yes" ;; *) check "provenance-fail-ticket-line" "$out" "*unknown-ticket*" ;; esac

# 14. provenance fails on a missing footer.
printf 'no footer here' >"$FAKE_DIR/body-23"
set +e
out="$(main_check_provenance o/r 23 2>&1)"; code=$?
set -e
check "provenance-missing-footer" "$code" "1"
case "$out" in *"missing-footer"*) check "provenance-missing-footer-line" "yes" "yes" ;; *) check "provenance-missing-footer-line" "$out" "*missing-footer*" ;; esac

# 15. provenance fails on a bad builder.
BADBUILD='body

## Agents & models

- Builder: unknown
- Reviewer: opencode / plan / m
- Ticket: t1
'
printf '%s' "$BADBUILD" >"$FAKE_DIR/body-24"
set +e
out="$(main_check_provenance o/r 24 2>&1)"; code=$?
set -e
check "provenance-bad-builder" "$code" "1"
case "$out" in *"bad-builder"*) check "provenance-bad-builder-line" "yes" "yes" ;; *) check "provenance-bad-builder-line" "$out" "*bad-builder*" ;; esac

# 15a. provenance passes a dsh builder with brain-only files.
DSHP_GOOD='body

## Agents & models

- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-61"
printf 'AGENTS.md\nRUNBOOKS.md\n.agents/skills/grilling/SKILL.md\n' >"$FAKE_DIR/files-61"
set +e
out="$(main_check_provenance o/r 61 2>&1)"; code=$?
set -e
check "provenance-dsh-pass" "$code" "0"

# 15a2. dsh builder + review-only ticket passes audit: no executor lane row
# can exist for dsh-dispatched work (brain path-scope above is the gate).
# (Audit section re-fixtured the log above, so re-append the tdsh1 row.)
printf '1700000009\t2026-01-01T00:00:09Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\ttdsh1\treview\t\n' >>"$Tstate/dispatch-log.tsv"
printf '%s' 'body

## Agents & models

- Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: tdsh1
' >"$FAKE_DIR/body-69"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-69"
set +e
out="$(main_check_provenance o/r 69 2>&1)"; code=$?
set -e
check "provenance-dsh-no-build-row-pass" "$code" "0"
case "$out" in *"role-lane-mismatch"*) check "provenance-dsh-no-build-row-line" "mismatch" "absent" ;; *) check "provenance-dsh-no-build-row-line" "yes" "yes" ;; esac

# 15a3. opencode builder + audits-only ticket still trips role-lane-mismatch.
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: taudit1
' >"$FAKE_DIR/body-79"
set +e
out="$(main_check_provenance o/r 79 2>&1)"; code=$?
set -e
check "provenance-opencode-no-build-row-fail" "$code" "1"
case "$out" in *"role-lane-mismatch"*) check "provenance-opencode-no-build-row-line" "yes" "yes" ;; *) check "provenance-opencode-no-build-row-line" "$out" "*role-lane-mismatch*" ;; esac

# 15b. provenance fails a dsh builder with a scripts/ file.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-62"
printf 'AGENTS.md\nscripts/evil.sh\n' >"$FAKE_DIR/files-62"
set +e
out="$(main_check_provenance o/r 62 2>&1)"; code=$?
set -e
check "provenance-dsh-scripts-fail" "$code" "1"
case "$out" in *"brain-scope"*) check "provenance-dsh-scripts-line" "yes" "yes" ;; *) check "provenance-dsh-scripts-line" "$out" "*brain-scope*" ;; esac

# 15c. provenance fails a dsh builder with an opencode/models/ file.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-66"
printf 'AGENTS.md\nopencode/models/build.json\n' >"$FAKE_DIR/files-66"
set +e
out="$(main_check_provenance o/r 66 2>&1)"; code=$?
set -e
check "provenance-dsh-models-fail" "$code" "1"
case "$out" in *"brain-scope"*) check "provenance-dsh-models-line" "yes" "yes" ;; *) check "provenance-dsh-models-line" "$out" "*brain-scope*" ;; esac

# 15d. provenance fails a dsh builder touching INIT.md.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-67"
printf 'AGENTS.md\nINIT.md\n' >"$FAKE_DIR/files-67"
set +e
out="$(main_check_provenance o/r 67 2>&1)"; code=$?
set -e
check "provenance-dsh-init-fail" "$code" "1"
case "$out" in *"brain-scope"*) check "provenance-dsh-init-line" "yes" "yes" ;; *) check "provenance-dsh-init-line" "$out" "*brain-scope*" ;; esac

# 15e. provenance fails a dsh builder with a prefix-trick path.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-68"
printf 'DECISIONS-evil/x.md\n' >"$FAKE_DIR/files-68"
set +e
out="$(main_check_provenance o/r 68 2>&1)"; code=$?
set -e
check "provenance-dsh-prefix-trick-fail" "$code" "1"

# 15f. provenance fails closed when the dsh file list cannot be fetched.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-63"
rm -f "$FAKE_DIR/files-63"; : >"$FAKE_DIR/filesfail-63"
set +e
out="$(main_check_provenance o/r 63 2>&1)"; code=$?
set -e
check "provenance-dsh-api-fail" "$code" "1"
case "$out" in *"brain-scope-unverified"*) check "provenance-dsh-api-fail-line" "yes" "yes" ;; *) check "provenance-dsh-api-fail-line" "$out" "*brain-scope-unverified*" ;; esac

# 15g. provenance fails an empty-model dsh builder as bad builder.
DSHP_EMPTY='body

## Agents & models

- Builder: dsh / orchestrator /
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
printf '%s' "$DSHP_EMPTY" >"$FAKE_DIR/body-64"
set +e
out="$(main_check_provenance o/r 64 2>&1)"; code=$?
set -e
check "provenance-dsh-empty-model-fail" "$code" "1"
case "$out" in *"bad-builder"*) check "provenance-dsh-empty-model-line" "yes" "yes" ;; *) check "provenance-dsh-empty-model-line" "$out" "*bad-builder*" ;; esac

# 15h. provenance fails a rename whose old path is out of scope.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-81"
printf 'AGENTS.md\nscripts/evil.sh\n' >"$FAKE_DIR/files-81"
set +e
out="$(main_check_provenance o/r 81 2>&1)"; code=$?
set -e
check "provenance-dsh-rename-fail" "$code" "1"
case "$out" in *"brain-scope"*) check "provenance-dsh-rename-line" "yes" "yes" ;; *) check "provenance-dsh-rename-line" "$out" "*brain-scope*" ;; esac

# 15h2. provenance fails a JSON rename (previous_filename out of scope).
cat >"$FAKE_DIR/filesjson-82" <<'JSON'
[{"filename":"DECISIONS/a.md","status":"renamed","previous_filename":"scripts/evil.sh"}]
JSON
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-82"
set +e
out="$(main_check_provenance o/r 82 2>&1)"; code=$?
set -e
check "provenance-dsh-rename-json-fail" "$code" "1"

# 15h3. provenance fails a removed out-of-scope path.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-83"
printf 'scripts/evil.sh\n' >"$FAKE_DIR/files-83"
set +e
out="$(main_check_provenance o/r 83 2>&1)"; code=$?
set -e
check "provenance-dsh-removed-fail" "$code" "1"

# 15i. provenance fails closed on an empty file list.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-84"
: >"$FAKE_DIR/files-84"
set +e
out="$(main_check_provenance o/r 84 2>&1)"; code=$?
set -e
check "provenance-dsh-empty-list-fail" "$code" "1"
case "$out" in *"empty file list"*|*"brain-scope-unverified"*) check "provenance-dsh-empty-list-line" "yes" "yes" ;; *) check "provenance-dsh-empty-list-line" "$out" "*empty/brain-scope-unverified*" ;; esac

# 15j. provenance fails closed on a truncated (>=3000) file list.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-85"
awk 'BEGIN{for(i=0;i<3000;i++)print "AGENTS.md"}' >"$FAKE_DIR/files-85"
set +e
out="$(main_check_provenance o/r 85 2>&1)"; code=$?
set -e
check "provenance-dsh-truncated-fail" "$code" "1"
case "$out" in *"truncated"*) check "provenance-dsh-truncated-line" "yes" "yes" ;; *) check "provenance-dsh-truncated-line" "$out" "*truncated*" ;; esac

# 15k. provenance fails a symlink at an allowlisted path.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-86"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-86"
printf 'shap86\n' >"$FAKE_DIR/sha-86"
printf '120000 AGENTS.md\n' >"$FAKE_DIR/tree-shap86"
printf 'false\n' >"$FAKE_DIR/trunc-shap86"
set +e
out="$(main_check_provenance o/r 86 2>&1)"; code=$?
set -e
check "provenance-dsh-symlink-fail" "$code" "1"
case "$out" in *"non-regular"*) check "provenance-dsh-symlink-line" "yes" "yes" ;; *) check "provenance-dsh-symlink-line" "$out" "*non-regular*" ;; esac

# 15l. provenance fails a gitlink (160000) at an allowlisted path.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-87"
printf 'DECISIONS/a.md\n' >"$FAKE_DIR/files-87"
printf 'shap87\n' >"$FAKE_DIR/sha-87"
printf '160000 DECISIONS/a.md\n' >"$FAKE_DIR/tree-shap87"
printf 'false\n' >"$FAKE_DIR/trunc-shap87"
set +e
main_check_provenance o/r 87 >/dev/null 2>&1; code=$?
set -e
check "provenance-dsh-gitlink-fail" "$code" "1"

# 15m. provenance fails non-.md under allowed dirs.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-88"
printf 'RUNBOOKS.md\nnotes.txt\n' >"$FAKE_DIR/files-88"
set +e
main_check_provenance o/r 88 >/dev/null 2>&1; code=$?
set -e
check "provenance-dsh-nondotmd-fail" "$code" "1"

# 15n. provenance fails case-variant INIT/TICKETS.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-89"
printf 'TICKETS.MD\n' >"$FAKE_DIR/files-89"
set +e
main_check_provenance o/r 89 >/dev/null 2>&1; code=$?
set -e
check "provenance-dsh-tickets-case-fail" "$code" "1"

# 15o. traversal message always prints under set -e (provenance).
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-90"
printf 'RUNBOOKS.md/../opencode/models/build.json\n' >"$FAKE_DIR/files-90"
set +e
out="$(set -e; main_check_provenance o/r 90 2>&1)"; code=$?
set -e
check "provenance-dsh-traversal-fail" "$code" "1"
case "$out" in *"brain-scope"*) check "provenance-dsh-traversal-line" "yes" "yes" ;; *) check "provenance-dsh-traversal-line" "$out" "*brain-scope*" ;; esac

# 15p. NUL-safe file handling is wired (-z output, no bare --name-only without -z).
case "$(grep -E 'name-only -z|name-status' "$HERE/pr-create.sh" || true)" in
  "") check "nul-safe-pr-create" "missing" "-z" ;;
  *) check "nul-safe-pr-create" "yes" "yes" ;;
esac

# 16. --last checks the last N merged PRs and reports the bad one.
printf '31\n32\n' >"$FAKE_DIR/list"
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-31"
printf '%s' "$BADB" >"$FAKE_DIR/body-32"
set +e
out="$(main_check_provenance --last 10 o/r 2>&1)"; code=$?
set -e
check "provenance-last-fails" "$code" "1"
case "$out" in *"o/r#32"*) check "provenance-last-names-pr" "yes" "yes" ;; *) check "provenance-last-names-pr" "$out" "*o/r#32*" ;; esac

# 17. --last passes when all are clean.
printf '31\n' >"$FAKE_DIR/list"
set +e
main_check_provenance --last 10 o/r >/dev/null 2>&1; code=$?
set -e
check "provenance-last-clean" "$code" "0"

# 17a. --last with an empty list exits 0 (nothing to check).
: >"$FAKE_DIR/list"
set +e
main_check_provenance --last 10 o/r >/dev/null 2>&1; code=$?
set -e
check "provenance-last-empty" "$code" "0"

# 17b. gh view failure is infra (exit 2), not a violation.
rm -f "$FAKE_DIR/body-99"
set +e
out="$(main_check_provenance o/r 99 2>&1)"; code=$?
set -e
check "provenance-gh-fail-infra" "$code" "2"

# 17c. missing dispatch log is infra (exit 2).
Tempty="$(mktemp -d)"
set +e
OPENCODE_EXEC_STATE="$Tempty" main_check_provenance o/r 21 >/dev/null 2>&1; code=$?
set -e
check "provenance-no-log-infra" "$code" "2"
rm -rf "$Tempty"
printf '31\n' >"$FAKE_DIR/list"

# 18. usage errors exit 2.
set +e
main_check_provenance >/dev/null 2>&1; c1=$?
main_check_provenance --last 0 o/r >/dev/null 2>&1; c2=$?
main_pr_merge o/r >/dev/null 2>&1; c3=$?
set -e
check "provenance-no-args-usage" "$c1" "2"
check "provenance-last-zero-usage" "$c2" "2"
check "merge-no-pr-usage" "$c3" "64"

# 19. audit script wires the provenance check with --last 10.
case "$(grep -E 'check-pr-provenance.sh.*--last 10' "$HERE/audit-lane-dispatch.sh" || true)" in
  "") check "audit-wires-provenance" "missing" "check-pr-provenance.sh --last 10" ;;
  *) check "audit-wires-provenance" "yes" "yes" ;;
esac

# 20. audit end-to-end: clean provenance exits 0, violations exit 1.
printf '40\n' >"$FAKE_DIR/list"
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-40"
set +e
out="$(env PROVENANCE_REPOS="o/r" OPENCODE_EXEC_STATE="$Tstate" \
  bash "$HERE/audit-lane-dispatch.sh" "$Tstate/dispatch-log.tsv" 2>&1)"; code=$?
set -e
check "audit-clean-exit-0" "$code" "0"
printf '%s' "$BADB" >"$FAKE_DIR/body-40"
set +e
out="$(env PROVENANCE_REPOS="o/r" OPENCODE_EXEC_STATE="$Tstate" \
  bash "$HERE/audit-lane-dispatch.sh" "$Tstate/dispatch-log.tsv" 2>&1)"; code=$?
set -e
check "audit-violation-exit-1" "$code" "1"
case "$out" in *"VIOLATION o/r#40"*) check "audit-violation-reported" "yes" "yes" ;; *) check "audit-violation-reported" "$out" "*VIOLATION o/r#40*" ;; esac
# 20a. audit with a violation exits nonzero (explicit).
printf '%s' "$BADB" >"$FAKE_DIR/body-40"
set +e
env PROVENANCE_REPOS="o/r" OPENCODE_EXEC_STATE="$Tstate" \
  bash "$HERE/audit-lane-dispatch.sh" "$Tstate/dispatch-log.tsv" >/dev/null 2>&1; code=$?
set -e
if [ "$code" -ne 0 ]; then check "audit-violation-nonzero" "yes" "yes"; else check "audit-violation-nonzero" "$code" "nonzero"; fi
# 20b. audit with a provenance infra error exits 2.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-40"
mv "$FAKE_DIR/list" "$FAKE_DIR/list.bak"
set +e
out="$(env PROVENANCE_REPOS="o/r" OPENCODE_EXEC_STATE="$Tstate" \
  bash "$HERE/audit-lane-dispatch.sh" "$Tstate/dispatch-log.tsv" 2>&1)"; code=$?
set -e
mv "$FAKE_DIR/list.bak" "$FAKE_DIR/list"
check "audit-infra-exit-2" "$code" "2"
case "$out" in *"PROVENANCE-SKIP"*) check "audit-infra-skip" "yes" "yes" ;; *) check "audit-infra-skip" "$out" "*PROVENANCE-SKIP*" ;; esac
# log path containing a slash is still treated as the log, not a repo.
set +e
out="$(env PROVENANCE_REPOS="o/r" OPENCODE_EXEC_STATE="$Tstate" \
  bash "$HERE/audit-lane-dispatch.sh" /nonexistent-dir/dispatch-log.tsv 2>&1)"; code=$?
set -e
case "$out" in *"no log at /nonexistent-dir/dispatch-log.tsv"*) check "audit-slash-log-not-repo" "yes" "yes" ;; *) check "audit-slash-log-not-repo" "$out" "*no log at ...*" ;; esac

# 21. round-2: newline/CR paths, builder env precedence, git diff failure.
# 21a. brain_path_allowed refuses embedded newline/CR directly.
set +e
brain_path_allowed "$(printf 'AGENTS.md\nDECISIONS/a.md')"; n1=$?
brain_path_allowed "$(printf 'AGENTS.md\rf')"; n2=$?
brain_path_allowed "AGENTS.md"; n3=$?
set -e
check "brain-path-newline-refused" "$n1" "1"
check "brain-path-cr-refused" "$n2" "1"
check "brain-path-clean-passes" "$n3" "0"

# 21b. brain_scope_offenders prints a CR-containing line as offender.
set +e
_cr_off="$(printf 'AGENTS.md\r\n' | brain_scope_offenders)"; _cr_rc=$?
set -e
check "scope-offenders-cr-rc0" "$_cr_rc" "0"
case "$_cr_off" in *"AGENTS.md"*) check "scope-offenders-cr-prints" "yes" "yes" ;; *) check "scope-offenders-cr-prints" "$_cr_off" "*AGENTS.md*" ;; esac

# 21c. merge refuses a single JSON filename whose split pieces look allowed.
# "AGENTS.md\nDECISIONS/a.md" would split into two allowlisted lines: must refuse via jq guard.
cat >"$FAKE_DIR/filesjson-91" <<'JSON'
[{"filename":"AGENTS.md\nDECISIONS/a.md"}]
JSON
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-91"
printf 'dev' >"$FAKE_DIR/base-91"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 91 2>&1)"; code=$?
set -e
check "merge-dsh-newline-json-refused" "$code" "1"
case "$out" in *"cannot list changed files"*|*"newline"*|"CR in path"*|*"out-of-scope"*) check "merge-dsh-newline-json-message" "yes" "yes" ;; *) check "merge-dsh-newline-json-message" "$out" "*cannot list/newline/out-of-scope*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-dsh-newline-json-no-merge" "merged" "not-merged"; else check "merge-dsh-newline-json-no-merge" "yes" "yes"; fi

# 21d. provenance refuses the same JSON newline fixture.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-92"
cat >"$FAKE_DIR/filesjson-92" <<'JSON'
[{"filename":"AGENTS.md\nDECISIONS/a.md"}]
JSON
set +e
out="$(main_check_provenance o/r 92 2>&1)"; code=$?
set -e
check "provenance-dsh-newline-json-fail" "$code" "1"
case "$out" in *"brain-scope-unverified"*|*"brain-scope"*) check "provenance-dsh-newline-json-line" "yes" "yes" ;; *) check "provenance-dsh-newline-json-line" "$out" "*brain-scope*" ;; esac

# 21e. merge refuses a CR path with a CR-specific message (plain-text fixture).
printf 'AGENTS.md\r\n' >"$FAKE_DIR/files-93"
printf '%s' "$DSHB_GOOD" >"$FAKE_DIR/body-93"
printf 'dev' >"$FAKE_DIR/base-93"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 93 2>&1)"; code=$?
set -e
check "merge-dsh-cr-refused" "$code" "1"
case "$out" in *"CR in path"*) check "merge-dsh-cr-message" "yes" "yes" ;; *) check "merge-dsh-cr-message" "$out" "*CR in path*" ;; esac

# 21f. provenance refuses a CR path.
printf '%s' "$DSHP_GOOD" >"$FAKE_DIR/body-94"
printf 'AGENTS.md\r\n' >"$FAKE_DIR/files-94"
set +e
out="$(main_check_provenance o/r 94 2>&1)"; code=$?
set -e
check "provenance-dsh-cr-fail" "$code" "1"
case "$out" in *"CR in path"*) check "provenance-dsh-cr-line" "yes" "yes" ;; *) check "provenance-dsh-cr-line" "$out" "*CR in path*" ;; esac

# 21g. pr-create: DSH_BUILDER_MODEL + opencode vars both set is refused; env-only is honored.
Tnl="$(mktemp -d)"
git -c init.defaultBranch=main init -q "$Tnl"
git -C "$Tnl" config user.email "t@t.t"
git -C "$Tnl" config user.name "t"
git -C "$Tnl" config commit.gpgsign false
printf 'base\n' >"$Tnl/AGENTS.md"
git -C "$Tnl" add -A
git -C "$Tnl" commit -qm base
git -C "$Tnl" update-ref refs/remotes/origin/main HEAD
git -C "$Tnl" checkout -q -b work-brain
printf 'more\n' >>"$Tnl/AGENTS.md"
git -C "$Tnl" add -A
git -C "$Tnl" commit -qm brain
export CAPTURE_BODY="$Tnl-created-both.txt"
set +e
out="$(cd "$Tnl" && env OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-both-env-refused" "$code" "64"
case "$out" in *"both set"*|"ambiguous builder"*) check "pr-create-both-env-message" "yes" "yes" ;; *) check "pr-create-both-env-message" "$out" "*both set/ambiguous*" ;; esac
# env-only (no opencode vars) is honored and stamps the dsh builder.
export CAPTURE_BODY="$Tnl-created-envonly.txt"
set +e
out="$(cd "$Tnl" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-envonly-honored" "$code" "0"
case "$(cat "$Tnl-created-envonly.txt")" in
  *"Builder: dsh / orchestrator / opencode-go/deepseek-v4.1-flash"*) check "pr-create-envonly-label" "yes" "yes" ;;
  *) check "pr-create-envonly-label" "$(cat "$Tnl-created-envonly.txt")" "*Builder: dsh / orchestrator / ...*" ;;
esac

# 21h. pr-create: a git filename with an embedded newline is refused before splitting.
git -C "$Tnl" checkout -q -b work-nl main
_nlfile="$Tnl/$(printf 'AGENTS.md\nDECISIONS-a.md')"
printf 'nl\n' >"$_nlfile"
git -C "$Tnl" add -A
git -C "$Tnl" commit -qm nl-change
set +e
out="$(cd "$Tnl" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-nl --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-newline-path-refused" "$code" "1"
case "$out" in *"newline in path"*|*"quoted/special path"*|*"out-of-scope"*) check "pr-create-newline-path-message" "yes" "yes" ;; *) check "pr-create-newline-path-message" "$out" "*newline/quoted/out-of-scope*" ;; esac


# 21h2. pr-create: trailing-newline filename refused by raw-byte guard (dsh path).
git -C "$Tnl" checkout -q -b work-trailnl main
_tn="$Tnl/trail.md
"
printf 'x\n' >"$_tn"
git -C "$Tnl" add -A
git -C "$Tnl" commit -qm trailnl
set +e
out="$(cd "$Tnl" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-trailnl --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-trailing-newline-refused" "$code" "1"
case "$out" in *"CR/newline in path"*|*"newline in path"*|*"CR in path"*) check "pr-create-trailing-newline-msg" "yes" "yes" ;; *) check "pr-create-trailing-newline-msg" "$out" "*newline*" ;; esac

# 21i. pr-create: a git diff failure reports "git diff failed", not "empty file list".
Tfailbin="$(mktemp -d)"
cat >"$Tfailbin/git" <<'FAKEGIT'
#!/bin/sh
case "$*" in
  *"diff --name-only -z"*) echo "fake git diff failure" >&2; exit 1 ;;
  *) exec /usr/bin/git "$@" ;;
esac
FAKEGIT
chmod +x "$Tfailbin/git"
git -C "$Tnl" checkout -q work-brain
set +e
out="$(cd "$Tnl" && env -u OPENCODE_AGENT -u OPENCODE_MODEL DSH_BUILDER_MODEL="opencode-go/deepseek-v4.1-flash" \
  PATH="$Tfailbin:$PATH" GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-brain --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-git-diff-failed" "$code" "1"
case "$out" in *"git diff failed"*) check "pr-create-git-diff-message" "yes" "yes" ;; *) check "pr-create-git-diff-message" "$out" "*git diff failed*" ;; esac
case "$out" in *"empty file list"*) check "pr-create-git-diff-not-empty" "empty-file-list" "git-diff-failed" ;; *) check "pr-create-git-diff-not-empty" "yes" "yes" ;; esac
rm -rf "$Tnl" "$Tfailbin"

# --- Role footer + scope gate -------------------------------------------------
ROLE_CFG="$Tworking/role-scope.json"
cat >"$ROLE_CFG" <<'EOF'
{
  "designer": ["design/**"],
  "tester": ["tests/**", "e2e/**", "playwright.config.*"],
  "build_forbidden": ["tests/**", "e2e/**", "playwright.config.*"]
}
EOF
DESIGNER_BODY='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: designer
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: tdes1
'
TESTER_BODY='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: tester
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
BUILD_ROLE_BODY='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: t1
'
# 22a. provenance: designer PR on design/** path passes with config.
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-120"
printf 'design/blueprint.md\n' >"$FAKE_DIR/files-120"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 120 2>&1)"; code=$?
set -e
check "provenance-role-designer-pass" "$code" "0"

# 22b. provenance: designer PR touching source fails role-scope.
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-121"
printf 'design/blueprint.md\nsrc/App.astro\n' >"$FAKE_DIR/files-121"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 121 2>&1)"; code=$?
set -e
check "provenance-role-designer-scope-fail" "$code" "1"
case "$out" in *"role-scope"*"src/App.astro"*) check "provenance-role-designer-scope-line" "yes" "yes" ;; *) check "provenance-role-designer-scope-line" "$out" "*role-scope*" ;; esac

# 22c. provenance: designer PR without .opencode-scope.json fails closed.
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-122"
printf 'design/blueprint.md\n' >"$FAKE_DIR/files-122"
set +e
out="$(ROLE_SCOPE_CONFIG="$Tworking/no-such-scope.json" main_check_provenance o/r 122 2>&1)"; code=$?
set -e
check "provenance-role-missing-config-fail" "$code" "1"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) check "provenance-role-missing-config-line" "yes" "yes" ;; *) check "provenance-role-missing-config-line" "$out" "*missing-or-invalid*" ;; esac

# 22d. provenance: bad Role value fails.
printf '%s' "${DESIGNER_BODY/Role: designer/Role: architect}" >"$FAKE_DIR/body-123"
printf 'design/blueprint.md\n' >"$FAKE_DIR/files-123"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 123 2>&1)"; code=$?
set -e
check "provenance-role-bad-fail" "$code" "1"
case "$out" in *"bad-role"*) check "provenance-role-bad-line" "yes" "yes" ;; *) check "provenance-role-bad-line" "$out" "*bad-role*" ;; esac

# 22e. provenance: build touching build_forbidden fails without verdict, passes with confirmed test-bug verdict.
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-124"
printf 'tests/e2e/checkout.spec.ts\n' >"$FAKE_DIR/files-124"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 124 2>&1)"; code=$?
set -e
check "provenance-role-build-forbidden-fail" "$code" "1"
case "$out" in *"role-scope"*"tests/e2e/checkout.spec.ts"*) check "provenance-role-build-forbidden-line" "yes" "yes" ;; *) check "provenance-role-build-forbidden-line" "$out" "*role-scope*" ;; esac
printf 'ts_epoch\tticket\tverdict\taudit_ref\tpath\tnote\n1700000010\tt1\ttest-bug\t1700000005\ttests/**\tconfirmed\n' >"$Tstate/verdicts.tsv"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 124 2>&1)"; code=$?
set -e
check "provenance-role-build-verdict-pass" "$code" "0"
rm -f "$Tstate/verdicts.tsv"

# 22f. merge: designer out-of-scope refused, never merges.
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-125"
printf 'dev' >"$FAKE_DIR/base-125"
printf 'src/App.astro\n' >"$FAKE_DIR/files-125"
: >"$FAKE_LOG"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 125 2>&1)"; code=$?
set -e
check "merge-role-designer-scope-refused" "$code" "1"
case "$out" in *"out-of-scope"*"src/App.astro"*) check "merge-role-designer-scope-line" "yes" "yes" ;; *) check "merge-role-designer-scope-line" "$out" "*out-of-scope*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-role-designer-scope-no-merge" "merged" "not-merged"; else check "merge-role-designer-scope-no-merge" "yes" "yes"; fi

# 22g. merge: unknown Role refused.
printf '%s' "${DESIGNER_BODY/Role: designer/Role: nope}" >"$FAKE_DIR/body-126"
printf 'dev' >"$FAKE_DIR/base-126"
printf 'design/blueprint.md\n' >"$FAKE_DIR/files-126"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 126 2>&1)"; code=$?
set -e
check "merge-role-bad-refused" "$code" "1"
case "$out" in *"unknown Role"*) check "merge-role-bad-line" "yes" "yes" ;; *) check "merge-role-bad-line" "$out" "*unknown Role*" ;; esac

# 22h. merge: tester PR on tests/** path merges with Role footer.
printf '%s' "$TESTER_BODY" >"$FAKE_DIR/body-127"
printf 'dev' >"$FAKE_DIR/base-127"
printf 'tests/e2e/a.spec.ts\n' >"$FAKE_DIR/files-127"
: >"$FAKE_LOG"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 127 2>&1)"; code=$?
set -e
check "merge-role-tester-pass" "$code" "0"

# 22i. pr-create: Role footer default build, designer/tester gates.
Trole="$(mktemp -d)"
git -c init.defaultBranch=main init -q "$Trole"
git -C "$Trole" config user.email "t@t.t"
git -C "$Trole" config user.name "t"
git -C "$Trole" config commit.gpgsign false
cp "$ROLE_CFG" "$Trole/.opencode-scope.json"
printf 'base\n' >"$Trole/README.md"
mkdir -p "$Trole/tests" "$Trole/src"
printf 'spec\n' >"$Trole/tests/é.spec.ts"
git -C "$Trole" add -A
git -C "$Trole" commit -qm base
git -C "$Trole" update-ref refs/remotes/origin/main HEAD
git -C "$Trole" checkout -q -b work-design
mkdir -p "$Trole/design"
printf 'bp\n' >"$Trole/design/blueprint.md"
git -C "$Trole" add -A
git -C "$Trole" commit -qm design
export CAPTURE_BODY="$Trole-designer.txt"
set +e
out="$(cd "$Trole" && OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design \
  --role designer --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-designer-pass" "$code" "0"
case "$(cat "$CAPTURE_BODY")" in
  *"Role: designer"*) check "pr-create-role-designer-line" "yes" "yes" ;;
  *) check "pr-create-role-designer-line" "$(cat "$CAPTURE_BODY" 2>/dev/null)" "*Role: designer*" ;;
esac
# designer touching source fails
git -C "$Trole" checkout -q -b work-design-bad main
git -C "$Trole" checkout -q work-design -- design/blueprint.md
mkdir -p "$Trole/src"
printf 'x\n' >"$Trole/src/App.astro"
git -C "$Trole" add -A
git -C "$Trole" commit -qm design-bad
set +e
out="$(cd "$Trole" && OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design-bad \
  --role designer --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-designer-out-of-scope" "$code" "1"
case "$out" in *"out-of-scope"*) check "pr-create-role-designer-out-of-scope-line" "yes" "yes" ;; *) check "pr-create-role-designer-out-of-scope-line" "$out" "*out-of-scope*" ;; esac
# designer missing config fails closed
set +e
out="$(cd "$Trole" && OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  ROLE_SCOPE_CONFIG="$Tworking/no-such-scope.json" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design \
  --role designer --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-designer-missing-config" "$code" "1"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) check "pr-create-role-designer-missing-config-line" "yes" "yes" ;; *) check "pr-create-role-designer-missing-config-line" "$out" "*missing-or-invalid*" ;; esac
# tester touching tests passes
git -C "$Trole" checkout -q -b work-test main
mkdir -p "$Trole/tests/e2e"
printf 'test\n' >"$Trole/tests/e2e/a.spec.ts"
git -C "$Trole" add -A
git -C "$Trole" commit -qm test
set +e
out="$(cd "$Trole" && OPENCODE_LANE=tester OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-test \
  --role tester --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-tester-pass" "$code" "0"
# tester touching source fails
git -C "$Trole" checkout -q work-design-bad
set +e
out="$(cd "$Trole" && OPENCODE_LANE=tester OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design-bad \
  --role tester --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-tester-scope-fail" "$code" "1"
# unknown role rejected
set +e
out="$(cd "$Trole" && OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-test \
  --role architect --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-role-unknown-rejected" "$code" "64"

# 22j. absent Role is refused at provenance and merge (no silent build default).
printf '%s' "$(printf '%s' "$GOOD_BODY" | grep -v '^- Role:')" >"$FAKE_DIR/body-130"
printf 'AGENTS.md\n' >"$FAKE_DIR/files-130"
set +e
out="$(main_check_provenance o/r 130 2>&1)"; code=$?
set -e
check "provenance-role-missing-fail" "$code" "1"
case "$out" in *"bad-role"*) check "provenance-role-missing-line" "yes" "yes" ;; *) check "provenance-role-missing-line" "$out" "*bad-role*" ;; esac
printf '%s' "$(printf '%s' "$GOOD_BODY" | grep -v '^- Role:')" >"$FAKE_DIR/body-131"
printf 'dev' >"$FAKE_DIR/base-131"
set +e
out="$(main_pr_merge o/r 131 2>&1)"; code=$?
set -e
check "merge-role-missing-refused" "$code" "1"
case "$out" in *"lacks a Role"*) check "merge-role-missing-line" "yes" "yes" ;; *) check "merge-role-missing-line" "$out" "*lacks a Role*" ;; esac

# 22k. designer/tester Role must match a dispatch-log lane row for the ticket.
printf '%s' "${TESTER_BODY/Ticket: t1/Ticket: tdes1}" >"$FAKE_DIR/body-132"
printf 'tests/e2e/a.spec.ts\n' >"$FAKE_DIR/files-132"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 132 2>&1)"; code=$?
set -e
check "provenance-role-lane-mismatch-fail" "$code" "1"
case "$out" in *"role-lane-mismatch"*) check "provenance-role-lane-mismatch-line" "yes" "yes" ;; *) check "provenance-role-lane-mismatch-line" "$out" "*role-lane-mismatch*" ;; esac

# 22l. base-ref per-repo config governs (platform root config would pass this).
cp "$ROLE_CFG" "$FAKE_DIR/scope-dev"
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-133"
printf 'dev' >"$FAKE_DIR/base-133"
printf 'tests/e2e/checkout.spec.ts\n' >"$FAKE_DIR/files-133"
set +e
out="$(unset ROLE_SCOPE_CONFIG; main_check_provenance o/r 133 2>&1)"; code=$?
set -e
check "provenance-base-config-fail" "$code" "1"
case "$out" in *"role-scope"*"tests/e2e/checkout.spec.ts"*) check "provenance-base-config-line" "yes" "yes" ;; *) check "provenance-base-config-line" "$out" "*role-scope*" ;; esac
set +e
out="$(unset ROLE_SCOPE_CONFIG; main_pr_merge o/r 133 2>&1)"; code=$?
set -e
check "merge-base-config-refused" "$code" "1"
rm -f "$FAKE_DIR/scope-dev"

# 22m. designer HTML under design/** is denied (zero code/HTML).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-135"
printf 'design/mock.html\n' >"$FAKE_DIR/files-135"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 135 2>&1)"; code=$?
set -e
check "provenance-designer-html-fail" "$code" "1"
case "$out" in *"design/mock.html"*) check "provenance-designer-html-line" "yes" "yes" ;; *) check "provenance-designer-html-line" "$out" "*design/mock.html*" ;; esac

# 22n. merge refuses a PR that touches .opencode-scope.json itself.
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-136"
printf 'dev' >"$FAKE_DIR/base-136"
printf 'AGENTS.md\n.opencode-scope.json\n' >"$FAKE_DIR/files-136"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 136 2>&1)"; code=$?
set -e
check "merge-config-touch-refused" "$code" "1"
case "$out" in *".opencode-scope.json"*) check "merge-config-touch-line" "yes" "yes" ;; *) check "merge-config-touch-line" "$out" "*.opencode-scope.json*" ;; esac

# 22o. pr-create: role derives from OPENCODE_LANE; disagreement refused.
export CAPTURE_BODY="$Trole-lane-designer.txt"
set +e
out="$(cd "$Trole" && env -u OPENCODE_ROLE OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design-bad \
  --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-lane-designer-derived-refused" "$code" "1"
set +e
out="$(cd "$Trole" && env -u OPENCODE_ROLE OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-lane-role-disagree-refused" "$code" "64"
case "$out" in *"disagrees with OPENCODE_LANE"*) check "pr-create-lane-role-disagree-msg" "yes" "yes" ;; *) check "pr-create-lane-role-disagree-msg" "$out" "*disagrees*" ;; esac
git -C "$Trole" checkout -q work-design
set +e
out="$(cd "$Trole" && env -u OPENCODE_ROLE OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-design \
  --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-lane-designer-derived-pass" "$code" "0"
case "$(cat "$CAPTURE_BODY")" in
  *"Role: designer"*) check "pr-create-lane-role-footer" "yes" "yes" ;;
  *) check "pr-create-lane-role-footer" "$(cat "$CAPTURE_BODY" 2>/dev/null)" "*Role: designer*" ;;
esac

# 22p. pr-create: rename out of a forbidden path (non-ASCII old name) refused.
git -C "$Trole" checkout -q -b work-rename main
mkdir -p "$Trole/src"
git -C "$Trole" mv "tests/é.spec.ts" src/x.ts
git -C "$Trole" commit -qm rename
set +e
out="$(cd "$Trole" && env -u OPENCODE_LANE -u OPENCODE_ROLE OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  ROLE_SCOPE_CONFIG="$ROLE_CFG" GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-rename \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-rename-out-refused" "$code" "1"
case "$out" in *"out-of-scope"*) check "pr-create-rename-out-line" "yes" "yes" ;; *) check "pr-create-rename-out-line" "$out" "*out-of-scope*" ;; esac

# 22q. pr-create: editing the gate config in the PR head cannot weaken it (base config + config path forbidden).
git -C "$Trole" checkout -q -b work-cfg main
printf '{"designer":["design/**"],"tester":["tests/**"],"build_forbidden":[],"platform":true}\n' >"$Trole/.opencode-scope.json"
printf 'evil\n' >"$Trole/tests/evil.spec.ts"
git -C "$Trole" add -A
git -C "$Trole" commit -qm weaken-gate
set +e
out="$(cd "$Trole" && env -u ROLE_SCOPE_CONFIG -u OPENCODE_LANE -u OPENCODE_ROLE OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-cfg \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-config-weaken-refused" "$code" "1"

# 22r. pr-create: build with missing config fails closed (not unrestricted).
git -C "$Trole" checkout -q work-test
set +e
out="$(cd "$Trole" && env -u OPENCODE_LANE -u OPENCODE_ROLE OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  ROLE_SCOPE_CONFIG="$Tworking/no-such-scope.json" \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-test \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-build-missing-config-refused" "$code" "1"
case "$out" in *"missing-or-invalid-.opencode-scope.json"*) check "pr-create-build-missing-config-line" "yes" "yes" ;; *) check "pr-create-build-missing-config-line" "$out" "*missing-or-invalid*" ;; esac


# 22s. pr-create fails closed when base ref exists without scope config (head has it; no fallback).
git -C "$Trole" checkout -q -b base-no-config main
git -C "$Trole" rm -q .opencode-scope.json
git -C "$Trole" commit -qm drop-config
git -C "$Trole" update-ref refs/remotes/origin/nocfgbase HEAD
git -C "$Trole" checkout -q work-test
set +e
out="$(cd "$Trole" && env -u ROLE_SCOPE_CONFIG -u ROLE_SCOPE_ALLOW_TESTS -u OPENCODE_LANE -u OPENCODE_ROLE OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base nocfgbase --head work-test \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-base-config-missing-refused" "$code" "1"
case "$out" in *"no .opencode-scope.json on origin/nocfgbase"*) check "pr-create-base-config-missing-line" "yes" "yes" ;; *) check "pr-create-base-config-missing-line" "$out" "*no .opencode-scope.json on origin/nocfgbase*" ;; esac

# 22t. --role tester without OPENCODE_LANE is refused (no unlaned spoof).
set +e
out="$(cd "$Trole" && env -u OPENCODE_LANE -u OPENCODE_ROLE OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-test \
  --role tester --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-tester-unlaned-refused" "$code" "64"
case "$out" in *"without OPENCODE_LANE"*) check "pr-create-tester-unlaned-msg" "yes" "yes" ;; *) check "pr-create-tester-unlaned-msg" "$out" "*without OPENCODE_LANE*" ;; esac

# 22u. merge refuses a footer Ticket absent from dispatch-log.tsv.
printf '%s' "${GOOD_BODY/Ticket: t1/Ticket: ghost-404}" >"$FAKE_DIR/body-137"
printf 'dev' >"$FAKE_DIR/base-137"
set +e
out="$(main_pr_merge o/r 137 2>&1)"; code=$?
set -e
check "merge-unknown-ticket-refused" "$code" "1"
case "$out" in *"not in dispatch-log.tsv"*) check "merge-unknown-ticket-line" "yes" "yes" ;; *) check "merge-unknown-ticket-line" "$out" "*not in dispatch-log*" ;; esac

# 22v. merge: designer Role whose latest builder lane is tester is refused.
printf '%s' "${DESIGNER_BODY/Ticket: tdes1/Ticket: t1}" >"$FAKE_DIR/body-138"
printf 'dev' >"$FAKE_DIR/base-138"
printf 'design/blueprint.md\n' >"$FAKE_DIR/files-138"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 138 2>&1)"; code=$?
set -e
check "merge-role-latest-lane-refused" "$code" "1"
case "$out" in *"latest builder-lane"*) check "merge-role-latest-lane-line" "yes" "yes" ;; *) check "merge-role-latest-lane-line" "$out" "*latest builder-lane*" ;; esac

# 22w. provenance: base fetch failure is infra (exit 2).
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-139"
: >"$FAKE_DIR/basefail-139"
set +e
out="$(main_check_provenance o/r 139 2>&1)"; code=$?
set -e
check "provenance-base-fail-infra" "$code" "2"

# 22x. provenance: narrow bootstrap (404 + config-only/brain-md diff, regular modes) passes.
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-141"
printf 'nocfgsha\n' >"$FAKE_DIR/base-141"
printf 'AGENTS.md\n.opencode-scope.json\n' >"$FAKE_DIR/files-141"
set +e
out="$(main_check_provenance o/r 141 2>&1)"; code=$?
set -e
check "provenance-bootstrap-real-pass" "$code" "0"
# 22x2. body marker alone does NOT skip scope (base has config here).
{ printf '%s' "$BUILD_ROLE_BODY"; printf '\nBootstrap exception: gate introduction recorded per ADR-011.\n'; } >"$FAKE_DIR/body-143"
printf 'dev' >"$FAKE_DIR/base-143"
printf 'tests/x.ts\n' >"$FAKE_DIR/files-143"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 143 2>&1)"; code=$?
set -e
check "provenance-bootstrap-marker-only-fail" "$code" "1"
# 22x3. bootstrap + tests/ path fails (scope applies beyond config+brain files).
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-146"
printf 'nocfgsha\n' >"$FAKE_DIR/base-146"
printf 'AGENTS.md\n.opencode-scope.json\ntests/x.ts\n' >"$FAKE_DIR/files-146"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 146 2>&1)"; code=$?
set -e
check "provenance-bootstrap-plus-tests-fail" "$code" "1"
# 22x4. bootstrap + symlink fails mode check inside bootstrap.
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-147"
printf 'nocfgsha\n' >"$FAKE_DIR/base-147"
printf 'AGENTS.md\n.opencode-scope.json\n' >"$FAKE_DIR/files-147"
printf 'shap147\n' >"$FAKE_DIR/sha-147"
printf '120000 .opencode-scope.json\n100644 AGENTS.md\n' >"$FAKE_DIR/tree-shap147"
printf 'false\n' >"$FAKE_DIR/trunc-shap147"
set +e
out="$(main_check_provenance o/r 147 2>&1)"; code=$?
set -e
check "provenance-bootstrap-symlink-fail" "$code" "1"
# 22x5. non-404 base fetch failure during bootstrap check is infra (exit 2).
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-148"
printf 'errsha\n' >"$FAKE_DIR/base-148"
printf 'AGENTS.md\n.opencode-scope.json\n' >"$FAKE_DIR/files-148"
set +e
out="$(main_check_provenance o/r 148 2>&1)"; code=$?
set -e
check "provenance-bootstrap-transient-infra" "$code" "2"

# 22y. provenance: designer PR with a symlink under design/ is refused (non-regular mode).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-142"
printf 'design/page.md\n' >"$FAKE_DIR/files-142"
printf 'shap142\n' >"$FAKE_DIR/sha-142"
printf '120000 design/page.md\n' >"$FAKE_DIR/tree-shap142"
printf 'false\n' >"$FAKE_DIR/trunc-shap142"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 142 2>&1)"; code=$?
set -e
check "provenance-designer-symlink-fail" "$code" "1"
case "$out" in *"non-regular"*) check "provenance-designer-symlink-line" "yes" "yes" ;; *) check "provenance-designer-symlink-line" "$out" "*non-regular*" ;; esac

# 22z. pr-create: designer symlink under design/ refused by mode gate.
git -C "$Trole" checkout -q -b work-symlink main
mkdir -p "$Trole/design"
ln -s ../README.md "$Trole/design/link.md"
git -C "$Trole" add -A
git -C "$Trole" commit -qm symlink
set +e
out="$(cd "$Trole" && env -u OPENCODE_ROLE OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  ROLE_SCOPE_CONFIG="$ROLE_CFG" GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-symlink \
  --role designer --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-designer-symlink-refused" "$code" "1"
case "$out" in *"non-regular"*) check "pr-create-designer-symlink-line" "yes" "yes" ;; *) check "pr-create-designer-symlink-line" "$out" "*non-regular*" ;; esac

# 22aa. pr-create: ROLE_SCOPE_CONFIG ignored without ROLE_SCOPE_ALLOW_TESTS (base config governs).
git -C "$Trole" checkout -q work-test
set +e
out="$(cd "$Trole" && env -u ROLE_SCOPE_ALLOW_TESTS -u OPENCODE_LANE -u OPENCODE_ROLE ROLE_SCOPE_CONFIG="$Tworking/platform-scope.json" OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-test \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-config-override-ignored" "$code" "1"
case "$out" in *"out-of-scope"*) check "pr-create-config-override-ignored-line" "yes" "yes" ;; *) check "pr-create-config-override-ignored-line" "$out" "*out-of-scope*" ;; esac

# 22ab. provenance: ROLE_SCOPE_CONFIG ignored without the test flag (scope-<baseoid> governs).
cp "$ROLE_CFG" "$FAKE_DIR/scope-dev"
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-144"
printf 'dev' >"$FAKE_DIR/base-144"
printf 'tests/e2e/checkout.spec.ts\n' >"$FAKE_DIR/files-144"
set +e
out="$({ unset ROLE_SCOPE_ALLOW_TESTS; ROLE_SCOPE_CONFIG="$Tworking/platform-scope.json" main_check_provenance o/r 144; } 2>&1)"; code=$?
set -e
case "$code" in 1|2) check "provenance-config-override-ignored" "1" "1" ;; *) check "provenance-config-override-ignored" "$code" "1-or-2" ;; esac
case "$out" in *"role-scope"*) check "provenance-config-override-ignored-line" "yes" "yes" ;; *) check "provenance-config-override-ignored-line" "$out" "*role-scope*" ;; esac
rm -f "$FAKE_DIR/scope-dev"

# 22ac. provenance: config fetched at baseRefOid SHA, not branch name.
cp "$ROLE_CFG" "$FAKE_DIR/scope-abc123sha"
printf '{"designer":["design/**"],"tester":["tests/**"],"build_forbidden":[],"platform":true}' >"$FAKE_DIR/scope-dev"
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-145"
printf 'dev' >"$FAKE_DIR/base-145"
printf 'abc123sha\n' >"$FAKE_DIR/oid-145"
printf 'tests/e2e/checkout.spec.ts\n' >"$FAKE_DIR/files-145"
set +e
out="$(main_check_provenance o/r 145 2>&1)"; code=$?
set -e
check "provenance-config-at-baseoid" "$code" "1"
case "$out" in *"role-scope"*"tests/e2e/checkout.spec.ts"*) check "provenance-config-at-baseoid-line" "yes" "yes" ;; *) check "provenance-config-at-baseoid-line" "$out" "*role-scope*" ;; esac
rm -f "$FAKE_DIR/scope-abc123sha" "$FAKE_DIR/scope-dev"

# 22ad. pr-create platform short-circuit still refuses symlinks (mode check runs).
git -C "$Trole" checkout -q work-symlink
set +e
out="$(cd "$Trole" && env -u OPENCODE_LANE -u OPENCODE_ROLE ROLE_SCOPE_CONFIG="$Tworking/platform-scope.json" OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-symlink \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-platform-symlink-refused" "$code" "1"
case "$out" in *"non-regular"*) check "pr-create-platform-symlink-line" "yes" "yes" ;; *) check "pr-create-platform-symlink-line" "$out" "*non-regular*" ;; esac

# 22ae. empty baseRefOid: audit infra (2), merge refused (1).
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-149"
: >"$FAKE_DIR/oidempty-149"
set +e
out="$(main_check_provenance o/r 149 2>&1)"; code=$?
set -e
check "provenance-empty-baseoid-infra" "$code" "2"
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-150"
printf 'dev' >"$FAKE_DIR/base-150"
: >"$FAKE_DIR/oidempty-150"
set +e
out="$(main_pr_merge o/r 150 2>&1)"; code=$?
set -e
check "merge-empty-baseoid-refused" "$code" "1"

# 22af. provenance: backslash-named designer symlink caught by mode check (no awk -v escape skip).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-153"
printf 'design/x\\ty.md\n' >"$FAKE_DIR/files-153"
printf 'shap153\n' >"$FAKE_DIR/sha-153"
printf '120000 design/x\\ty.md\n' >"$FAKE_DIR/tree-shap153"
printf 'false\n' >"$FAKE_DIR/trunc-shap153"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 153 2>&1)"; code=$?
set -e
check "provenance-backslash-symlink-fail" "$code" "1"
case "$out" in *"non-regular"*) check "provenance-backslash-symlink-line" "yes" "yes" ;; *) check "provenance-backslash-symlink-line" "$out" "*non-regular*" ;; esac

# 22ag. provenance: symlinked ancestor (design -> ../src) caught for design/x.md.
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-154"
printf 'design/x.md\n' >"$FAKE_DIR/files-154"
printf 'shap154\n' >"$FAKE_DIR/sha-154"
printf '120000 design\n' >"$FAKE_DIR/tree-shap154"
printf 'false\n' >"$FAKE_DIR/trunc-shap154"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 154 2>&1)"; code=$?
set -e
check "provenance-ancestor-symlink-fail" "$code" "1"
case "$out" in *"non-regular"*) check "provenance-ancestor-symlink-line" "yes" "yes" ;; *) check "provenance-ancestor-symlink-line" "$out" "*non-regular*" ;; esac

# 22ah. provenance: bootstrap with >=3000 files is not exempt (truncation guard).
printf '%s' "$BUILD_ROLE_BODY" >"$FAKE_DIR/body-155"
printf 'nocfgsha\n' >"$FAKE_DIR/base-155"
awk 'BEGIN{for(i=0;i<3000;i++)print "AGENTS.md"; print ".opencode-scope.json"}' >"$FAKE_DIR/files-155"
set +e
out="$(main_check_provenance o/r 155 2>&1)"; code=$?
set -e
check "provenance-bootstrap-truncated-fail" "$code" "1"
case "$out" in *"cannot fetch base .opencode-scope.json"*) check "provenance-bootstrap-truncated-reason" "yes" "yes" ;; *) check "provenance-bootstrap-truncated-reason" "$out" "*cannot fetch base*" ;; esac

# 22ai. merge: backslash-named designer symlink refused (mode check, merge side).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-156"
printf 'dev' >"$FAKE_DIR/base-156"
printf 'design/x\\ty.md\n' >"$FAKE_DIR/files-156"
printf 'shap156\n' >"$FAKE_DIR/sha-156"
printf '120000 design/x\\ty.md\n' >"$FAKE_DIR/tree-shap156"
printf 'false\n' >"$FAKE_DIR/trunc-shap156"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 156 2>&1)"; code=$?
set -e
check "merge-backslash-symlink-refused" "$code" "1"
case "$out" in *"non-regular"*) check "merge-backslash-symlink-line" "yes" "yes" ;; *) check "merge-backslash-symlink-line" "$out" "*non-regular*" ;; esac

# 22aj. merge: ancestor-symlink designer path refused (mode check, merge side).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-157"
printf 'dev' >"$FAKE_DIR/base-157"
printf 'design/x.md\n' >"$FAKE_DIR/files-157"
printf 'shap157\n' >"$FAKE_DIR/sha-157"
printf '120000 design\n' >"$FAKE_DIR/tree-shap157"
printf 'false\n' >"$FAKE_DIR/trunc-shap157"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 157 2>&1)"; code=$?
set -e
check "merge-ancestor-symlink-refused" "$code" "1"
case "$out" in *"non-regular"*) check "merge-ancestor-symlink-line" "yes" "yes" ;; *) check "merge-ancestor-symlink-line" "$out" "*non-regular*" ;; esac

# 22ak. pr-create designer: trailing-newline filename refused (raw-byte guard, role path).
git -C "$Trole" checkout -q -b work-trailnl2 main
mkdir -p "$Trole/design"
_tn2="$Trole/design/x.md
"
printf 'x\n' >"$_tn2"
git -C "$Trole" add -A
git -C "$Trole" commit -qm trailnl2
set +e
out="$(cd "$Trole" && env -u OPENCODE_ROLE OPENCODE_LANE=designer OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  ROLE_SCOPE_CONFIG="$ROLE_CFG" GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-trailnl2 \
  --role designer --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-designer-trailing-newline-refused" "$code" "1"
case "$out" in *"CR/newline in path"*|*"newline in path"*) check "pr-create-designer-trailing-newline-msg" "yes" "yes" ;; *) check "pr-create-designer-trailing-newline-msg" "$out" "*newline*" ;; esac

# 22al. provenance: newline-injected tree entry cannot spoof a symlink mode (tree guard).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-158"
printf 'design/x.md\n' >"$FAKE_DIR/files-158"
printf 'shap158\n' >"$FAKE_DIR/sha-158"
cat >"$FAKE_DIR/treejson-shap158" <<'JSON'
{"truncated":false,"tree":[{"mode":"100644","path":"a\n100644 design/x.md"},{"mode":"120000","path":"design/x.md"}]}
JSON
printf 'false\n' >"$FAKE_DIR/trunc-shap158"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 158 2>&1)"; code=$?
set -e
check "provenance-tree-newline-guard-fail" "$code" "1"
case "$out" in *"newline-or-cr-in-tree-path"*) check "provenance-tree-newline-guard-line" "yes" "yes" ;; *) check "provenance-tree-newline-guard-line" "$out" "*newline-or-cr-in-tree-path*" ;; esac

# 22am. merge: newline-injected tree entry refused (tree guard, merge side).
printf 'dev' >"$FAKE_DIR/base-158"
printf 'abc158sha\n' >"$FAKE_DIR/oid-158"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_pr_merge o/r 158 2>&1)"; code=$?
set -e
check "merge-tree-newline-guard-refused" "$code" "1"
case "$out" in *"newline-or-cr-in-tree-path"*) check "merge-tree-newline-guard-line" "yes" "yes" ;; *) check "merge-tree-newline-guard-line" "$out" "*newline-or-cr-in-tree-path*" ;; esac

# 22an. clean-tree positive control: regular-mode tree passes provenance (fake runs production jq cleanly).
printf '%s' "$DESIGNER_BODY" >"$FAKE_DIR/body-159"
printf 'design/x.md\n' >"$FAKE_DIR/files-159"
printf 'shap159\n' >"$FAKE_DIR/sha-159"
cat >"$FAKE_DIR/treejson-shap159" <<'JSON'
{"truncated":false,"tree":[{"mode":"100644","path":"design/blueprint.md"},{"mode":"100644","path":"design/x.md"}]}
JSON
printf 'false\n' >"$FAKE_DIR/trunc-shap159"
set +e
out="$(ROLE_SCOPE_CONFIG="$ROLE_CFG" main_check_provenance o/r 159 2>&1)"; code=$?
set -e
check "provenance-clean-tree-pass" "$code" "0"

# 22ao. pr-create platform branch fails closed with no origin/<base> ref (no HEAD^1 fallback).
Tnoorigin="$(mktemp -d)"
git -c init.defaultBranch=main init -q "$Tnoorigin"
git -C "$Tnoorigin" config user.email "t@t.t"; git -C "$Tnoorigin" config user.name "t"; git -C "$Tnoorigin" config commit.gpgsign false
printf 'base\n' >"$Tnoorigin/README.md"
git -C "$Tnoorigin" add -A; git -C "$Tnoorigin" commit -qm base
git -C "$Tnoorigin" checkout -q -b work-noorigin
printf 'more\n' >>"$Tnoorigin/README.md"
git -C "$Tnoorigin" add -A; git -C "$Tnoorigin" commit -qm change
set +e
out="$(cd "$Tnoorigin" && env -u OPENCODE_LANE -u OPENCODE_ROLE ROLE_SCOPE_CONFIG="$Tworking/platform-scope.json" OPENCODE_AGENT=build OPENCODE_MODEL=opencode-go/muse-spark-1.3-contributor \
  GH_AGENT="$Tworking/fake-create.sh" bash "$PCREATE_ABS" --repo o/r --base main --head work-noorigin \
  --role build --title x --body y 2>&1)"; code=$?
set -e
check "pr-create-platform-no-origin-refused" "$code" "1"
case "$out" in *"cannot diff"*) check "pr-create-platform-no-origin-line" "yes" "yes" ;; *) check "pr-create-platform-no-origin-line" "$out" "*cannot diff*" ;; esac
rm -rf "$Tnoorigin"

# 22ap. provenance: duplicate Builder footer line is a violation.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-160"
printf -- '- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n' >>"$FAKE_DIR/body-160"
set +e
out="$(main_check_provenance o/r 160 2>&1)"; code=$?
set -e
check "provenance-duplicate-builder-fail" "$code" "1"
case "$out" in *"duplicate-footer-line"*) check "provenance-duplicate-builder-line" "yes" "yes" ;; *) check "provenance-duplicate-builder-line" "$out" "*duplicate-footer-line*" ;; esac

# 22aq. merge: duplicate Builder footer line refused.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-161"
printf -- '- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n' >>"$FAKE_DIR/body-161"
printf 'dev' >"$FAKE_DIR/base-161"
set +e
out="$(main_pr_merge o/r 161 2>&1)"; code=$?
set -e
check "merge-duplicate-builder-refused" "$code" "1"
case "$out" in *"duplicate Builder"*) check "merge-duplicate-builder-line" "yes" "yes" ;; *) check "merge-duplicate-builder-line" "$out" "*duplicate Builder*" ;; esac

# 22ar. provenance: same-family reviewer is a violation (builder muse, reviewer muse).
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: opencode / plan / opencode-go/muse-other
- Ticket: t1
' >"$FAKE_DIR/body-200"
set +e
out="$(main_check_provenance o/r 200 2>&1)"; code=$?
set -e
check "provenance-same-family-fail" "$code" "1"
case "$out" in *"reviewer-same-family"*) check "provenance-same-family-line" "yes" "yes" ;; *) check "provenance-same-family-line" "$out" "*reviewer-same-family*" ;; esac

# 22as. provenance: missing review-lane dispatch row is a violation (tbuild3: build row only).
printf '%s' 'body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5
- Ticket: tbuild3
' >"$FAKE_DIR/body-201"
set +e
out="$(main_check_provenance o/r 201 2>&1)"; code=$?
set -e
check "provenance-no-review-row-fail" "$code" "1"
case "$out" in *"reviewer-no-evidence"*) check "provenance-no-review-row-line" "yes" "yes" ;; *) check "provenance-no-review-row-line" "$out" "*reviewer-no-evidence*" ;; esac

# 22at. provenance: different-family reviewer + review row present is clean.
printf '%s' "$GOOD_BODY" >"$FAKE_DIR/body-202"
set +e
out="$(main_check_provenance o/r 202 2>&1)"; code=$?
set -e
check "provenance-diff-family-with-row-pass" "$code" "0"

# 23. G1 taxonomy: exactly one model-family definition across scripts/*.sh
# (dispatch-rules.sh dr_model_family; keyword table unified there, so the
# former prefix-only expectation claude -> "claude" becomes anthropic per
# the check-model-routing keyword ("*claude*" -> anthropic); gemini/kimi
# likewise map to google/moonshot).
_fam_defs="$(grep -hE '^(dr_model_family|model_family|family)\(\)' "$HERE"/*.sh | wc -l | tr -d ' ')"
check "taxonomy-single-definition" "$_fam_defs" "1"
check "taxonomy-dr-def-in-dispatch-rules" "$(grep -c '^dr_model_family()' "$HERE/dispatch-rules.sh" | tr -d ' ')" "1"
check "taxonomy-fam-claude" "$(dr_model_family opencode-go/Claude-X)" "anthropic"
check "taxonomy-fam-gemini" "$(dr_model_family opencode-go/gemini-2.5-flash)" "google"
check "taxonomy-fam-kimi" "$(dr_model_family nvidia/moonshotai/kimi-k3.1-pro)" "moonshot"
check "taxonomy-fam-minimax" "$(dr_model_family nvidia/minimaxai/minimax-m3.1-flash)" "minimax"
check "taxonomy-fam-plain" "$(dr_model_family plainmodel)" "plainmodel"
check "taxonomy-fam-prefix-fallback" "$(dr_model_family acme/quux-9-pro)" "quux"
# S3 suffix normalization: '(unverified)' stamp suffix must not leak
# into family derivation, including no-hyphen models.
check "taxonomy-fam-unverified-suffix-glm" "$(dr_model_family "opencode-go/glm-5.3-flash (unverified)")" "glm"
check "taxonomy-fam-unverified-suffix-plain" "$(dr_model_family "plainmodel (unverified)")" "plainmodel"
check "taxonomy-fam-unverified-suffix-claude" "$(dr_model_family "opencode-go/claude-haiku-5-5 (unverified)")" "anthropic"

# 23b. G1 lib units: outcome lookup prints the row model; CI predicate edges.
check "prgate-outcome-model" "$(prgate_review_outcome "$Tstate" trevf1 deadbeef)" "nvidia/minimaxai/minimax-m3.1-flash"
set +e
prgate_review_outcome "$Tstate" trevf1 wronghead >/dev/null 2>&1; _oc=$?
set -e
check "prgate-outcome-head-mismatch-rc" "$_oc" "1"
# 23b2. Latest matching verdict wins (file order): ok -> rejected refuses;
# rejected -> ok (re-review approve) passes with the latest model.
_latest_state="$(mktemp -d)"
printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\n' >"$_latest_state/review-outcomes.tsv"
printf '1700000100\t2026-01-01T00:01:40Z\tlt1\tlatestsha\tok\tmodel/ok\t\n' >>"$_latest_state/review-outcomes.tsv"
printf '1700000101\t2026-01-01T00:01:41Z\tlt1\tlatestsha\trejected\tmodel/rej\t\n' >>"$_latest_state/review-outcomes.tsv"
set +e
prgate_review_outcome "$_latest_state" lt1 latestsha >/dev/null 2>&1; _oc=$?
set -e
check "prgate-latest-rejected-refuses" "$_oc" "1"
printf '1700000102\t2026-01-01T00:01:42Z\tlt1\tlatestsha\tok\tmodel/ok2\t\n' >>"$_latest_state/review-outcomes.tsv"
check "prgate-latest-ok-rereview-passes" "$(prgate_review_outcome "$_latest_state" lt1 latestsha)" "model/ok2"
# 23b3. ADR-016 revocation: a later unverified row (8th col present)
# supersedes an earlier ok for the same ticket+head; unverified-only
# also refuses; a later ok re-review recovers. Legacy 7-col rows above
# the 8-col append prove mixed-width tolerance.
printf '1700000103\t2026-01-01T00:01:43Z\tlt1\tlatestsha\tunverified\tmodel/ok2\treview\trc-nonzero\n' >>"$_latest_state/review-outcomes.tsv"
set +e
prgate_review_outcome "$_latest_state" lt1 latestsha >/dev/null 2>&1; _oc=$?
set -e
check "prgate-latest-unverified-revokes-ok-refuses" "$_oc" "1"
printf '1700000104\t2026-01-01T00:01:44Z\tlt1\tlatestsha\tok\tmodel/ok3\treview\tmarker\n' >>"$_latest_state/review-outcomes.tsv"
check "prgate-latest-ok-after-unverified-passes" "$(prgate_review_outcome "$_latest_state" lt1 latestsha)" "model/ok3"
printf '1700000105\t2026-01-01T00:01:45Z\tlt2\tothersha\tunverified\tmodel/x\treview\tmissing\n' >>"$_latest_state/review-outcomes.tsv"
set +e
prgate_review_outcome "$_latest_state" lt2 othersha >/dev/null 2>&1; _oc=$?
set -e
check "prgate-unverified-only-refuses" "$_oc" "1"
# Vocabulary guard (ADR-016): every outcome value in the fixture state
# files and the shared $Tstate file stays within {ok,rejected,unverified}.
set +e
awk -F'\t' 'FNR==1{next} $5!="" && $5!="ok" && $5!="rejected" && $5!="unverified" {bad=1} END{exit bad}' "$_latest_state/review-outcomes.tsv" "$Tstate/review-outcomes.tsv"; _oc=$?
set -e
check "prgate-outcome-vocabulary-subset" "$_oc" "0"
rm -rf "$_latest_state"

# 23b4. S3 as-run merge semantics (main_pr_merge against $Tstate):
# sidecar mismatch refuses (named, no merge call); latest unknown
# stamps '<model> (unverified)'; latest ok stamps the plain as-run
# model. Setup: t-asrun9 build+review dispatch rows, ok outcome row,
# then sidecar rows appended in sequence (latest wins).
printf '1700000040\t2026-01-01T00:00:40Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt-asrun9\tbuild\t\tsvc-a\t%s\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700000041\t2026-01-01T00:00:41Z\treview\tplan\t%s\thigh\tt-asrun9\treview\t\n' "$(review_field model)" >>"$Tstate/dispatch-log.tsv"
printf '1700000042\t2026-01-01T00:00:42Z\tt-asrun9\tdeadbeef\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
asrun_body() { # <pr>: body fixture for ticket t-asrun9 (reviewer none yet)
  printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n- Role: build\n- Reviewer: none yet\n- Ticket: t-asrun9\n' >"$FAKE_DIR/body-$1"
  printf 'dev' >"$FAKE_DIR/base-$1"
}
printf '1700000043\tt-asrun9\to/r\tdeadbeef\t%s\topencode-go/deepseek-v4\tmismatch\n' "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
asrun_body 901
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 901 2>&1)"; code=$?
set -e
check "asrun-mismatch-refuses" "$code" "1"
case "$out" in *"mismatch"*) check "asrun-mismatch-named" "yes" "yes" ;; *) check "asrun-mismatch-named" "$out" "*mismatch*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "asrun-mismatch-no-merge" "merged" "not-merged"; else check "asrun-mismatch-no-merge" "yes" "yes"; fi
printf '1700000044\tt-asrun9\to/r\tdeadbeef\t%s\t\tunknown\n' "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
asrun_body 902
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 902 2>&1)"; code=$?
set -e
check "asrun-unknown-merges" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-902")" in
  *"Reviewer: opencode / plan / $(review_field model) (unverified)"*) check "asrun-unknown-stamps-unverified" "yes" "yes" ;;
  *) check "asrun-unknown-stamps-unverified" "$(cat "$FAKE_DIR/edited-body-902")" "* (unverified)*" ;;
esac
printf '1700000045\tt-asrun9\to/r\tdeadbeef\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
asrun_body 903
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 903 2>&1)"; code=$?
set -e
check "asrun-ok-merges" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-903")" in
  *"Reviewer: opencode / plan / $(review_field model)"*" (unverified)"*) check "asrun-ok-stamps-plain" "suffixed" "plain" ;;
  *"Reviewer: opencode / plan / $(review_field model)"*) check "asrun-ok-stamps-plain" "yes" "yes" ;;
  *) check "asrun-ok-stamps-plain" "$(cat "$FAKE_DIR/edited-body-903")" "*Reviewer: opencode / plan*" ;;
esac
# Explicit --reviewer-model vs as-run (S3 fix): latest outcome row says
# model B (custom/b-model), latest sidecar ok says as-run A
# (custom/a-model). Explicit B refuses (superseded outcome model);
# explicit A merges and stamps A plain.
printf '1700000046\t2026-01-01T00:00:46Z\tt-asrun9\tdeadbeef\tok\tcustom/b-model\treview\n' >>"$Tstate/review-outcomes.tsv"
printf '1700000047\tt-asrun9\to/r\tdeadbeef\tcustom/b-model\tcustom/a-model\tok\n' >>"$Tstate/review-model-checks.tsv"
asrun_body 904
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 904 --reviewer-model custom/b-model 2>&1)"; code=$?
set -e
check "asrun-explicit-outcome-model-refuses" "$code" "1"
case "$out" in *"disagrees with stamped reviewer model 'custom/a-model'"*) check "asrun-explicit-refusal-named" "yes" "yes" ;; *) check "asrun-explicit-refusal-named" "$out" "*custom/a-model*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "asrun-explicit-refusal-no-merge" "merged" "not-merged"; else check "asrun-explicit-refusal-no-merge" "yes" "yes"; fi
asrun_body 905
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 905 --reviewer-model custom/a-model 2>&1)"; code=$?
set -e
check "asrun-explicit-asrun-model-merges" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-905")" in
  *"Reviewer: opencode / plan / custom/a-model"*) check "asrun-explicit-asrun-stamps-a" "yes" "yes" ;;
  *) check "asrun-explicit-asrun-stamps-a" "$(cat "$FAKE_DIR/edited-body-905")" "*custom/a-model*" ;;
esac
# S6 default-branch ruleset gate (sonnet-audit): base == detected
# default (main) requires a verified active covering ruleset;
# PR_MERGE_ALLOWED_BASES can never open it. Fake rulesets file per case.
s6_body() { # <pr>: standard t1 body (reviewer none yet)
  printf '%s' "$NONE_YET" >"$FAKE_DIR/body-$1"
}
printf 'main' >"$FAKE_DIR/base-920"; s6_body 920; rm -f "$FAKE_DIR/rulesets" "$FAKE_DIR/defaultbranch"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 920 2>&1)"; code=$?
set -e
check "s6-main-ruleset-covering-proceeds" "$code" "0"
printf '[]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-921"; s6_body 921
: >"$FAKE_LOG"
set +e
out="$(PR_MERGE_ALLOWED_BASES=main main_pr_merge o/r 921 2>&1)"; code=$?
set -e
check "s6-main-no-ruleset-allowlist-cannot-open-rc64" "$code" "64"
case "$out" in *"ruleset"*) check "s6-main-no-ruleset-named" "yes" "yes" ;; *) check "s6-main-no-ruleset-named" "$out" "*ruleset*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "s6-main-no-ruleset-no-merge" "merged" "not-merged"; else check "s6-main-no-ruleset-no-merge" "yes" "yes"; fi
printf '[{"name":"protect-main","enforcement":"disabled","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-922"; s6_body 922
set +e
out="$(main_pr_merge o/r 922 2>&1)"; code=$?
set -e
check "s6-main-disabled-ruleset-refuses" "$code" "64"
printf '[{"name":"protect-dev","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/dev"],"exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-923"; s6_body 923
set +e
out="$(main_pr_merge o/r 923 2>&1)"; code=$?
set -e
check "s6-main-devonly-ruleset-refuses" "$code" "64"
printf '[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main","refs/heads/dev"],"exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf 'production' >"$FAKE_DIR/base-924"; s6_body 924
set +e
out="$(main_pr_merge o/r 924 2>&1)"; code=$?
set -e
check "s6-production-still-refused-with-ruleset" "$code" "64"
printf 'dev' >"$FAKE_DIR/base-925"; s6_body 925
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 925 2>&1)"; code=$?
set -e
check "s6-dev-nondefault-proceeds" "$code" "0"
printf '[{"name":"protect-default","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-926"; s6_body 926
set +e
out="$(main_pr_merge o/r 926 2>&1)"; code=$?
set -e
check "s6-main-default-pattern-covers" "$code" "0"
# Literal ~DEFAULT_BRANCH token exclude vetoes when branch is default.
printf '[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":["~DEFAULT_BRANCH"]}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-927"; s6_body 927
set +e
out="$(main_pr_merge o/r 927 2>&1)"; code=$?
set -e
check "s6-main-default-token-exclude-vetoes" "$code" "64"
# Schema strictness: string-typed include is non-covering (no substring semantics).
printf '[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":"refs/heads/main","exclude":[]}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-928"; s6_body 928
set +e
out="$(main_pr_merge o/r 928 2>&1)"; code=$?
set -e
check "s6-main-string-include-refuses" "$code" "64"
# Schema strictness: string-typed exclude is malformed -> non-covering refuse.
printf '[{"name":"protect-main","enforcement":"active","target":"branch","conditions":{"ref_name":{"include":["refs/heads/main"],"exclude":"refs/heads/main"}}}]' >"$FAKE_DIR/rulesets"
printf 'main' >"$FAKE_DIR/base-929"; s6_body 929
set +e
out="$(main_pr_merge o/r 929 2>&1)"; code=$?
set -e
check "s6-main-string-exclude-refuses" "$code" "64"
rm -f "$FAKE_DIR/rulesets"
# Detection failure + candidate default (main) refuses fail-closed even
# with allowlist override: gh api fails and cwd repo origin != o/r, so
# the repo-bound origin/HEAD fallback must not spoof detection.
printf 'fail\n' >"$FAKE_DIR/defaultbranch-fail"
printf 'main' >"$FAKE_DIR/base-930"; s6_body 930
: >"$FAKE_LOG"
set +e
out="$(PR_MERGE_ALLOWED_BASES=main main_pr_merge o/r 930 2>&1)"; code=$?
set -e
check "s6-detection-failure-candidate-refuses" "$code" "64"
case "$out" in *"cannot detect the repository default branch"*) check "s6-detection-failure-named" "yes" "yes" ;; *) check "s6-detection-failure-named" "$out" "*cannot detect*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "s6-detection-failure-no-merge" "merged" "not-merged"; else check "s6-detection-failure-no-merge" "yes" "yes"; fi
# Fallback positive: inside a temp repo whose origin IS o/r, the
# repo-bound origin/HEAD fallback resolves main despite gh failure.
_fbdir="$Tworking/fallback-repo"; mkdir -p "$_fbdir"
git init -q "$_fbdir"
git -C "$_fbdir" remote add origin https://github.com/o/r.git
git -C "$_fbdir" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
_fb_out="$(cd "$_fbdir" && prgate_default_branch o/r 2>/dev/null || true)"
rm -f "$FAKE_DIR/defaultbranch-fail"
check "s6-fallback-positive-repo-bound" "$_fb_out" "main"
# P2-1 (S4): pr-gate env hooks ignored without ROLE_SCOPE_ALLOW_TESTS --
# GH_AGENT=fake-gh (which logs to FAKE_LOG) must NOT be called;
# prgate_fetch_detail falls to the sibling gh-agent.sh stub beside a
# copied pr-gate.sh. With the flag the env hook wins (and every other
# case in this suite already runs under the exported flag).
_p21dir="$Tworking/p21"; mkdir -p "$_p21dir"
cp "$HERE/pr-gate.sh" "$_p21dir/pr-gate.sh"
cat >"$_p21dir/gh-agent.sh" <<'SIBEOF'
#!/usr/bin/env bash
printf 'SIBLING-GH-USED %s\n' "$*" >>"$FAKE_LOG"
printf '{"number": 5}\n'
SIBEOF
chmod +x "$_p21dir/gh-agent.sh"
: >"$FAKE_LOG"
set +e
(cd "$_p21dir" && env -u ROLE_SCOPE_ALLOW_TESTS GH_AGENT="$Tworking/fake-gh.sh" FAKE_LOG="$FAKE_LOG" FAKE_DIR="$FAKE_DIR" bash -c '. ./pr-gate.sh; prgate_fetch_detail o/r 5 "$1"' _ "$Tworking/p21-out.json") >/dev/null 2>&1; _p21rc=$?
set -e
if grep -qF "SIBLING-GH-USED" "$FAKE_LOG" && ! grep -qE "^pr view" "$FAKE_LOG"; then check "p21-hook-ignored-without-flag" "yes" "yes"; else check "p21-hook-ignored-without-flag" "$(cat "$FAKE_LOG")" "SIBLING-GH-USED-only"; fi
check "p21-hook-ignored-fetch-rc" "$_p21rc" "0"
# prgate_review_model unit: latest sidecar row wins, missing -> unknown.
check "prgate-asrun-latest-ok" "$(prgate_review_model "$Tstate" t-asrun9 deadbeef)" "ok custom/a-model"
check "prgate-asrun-missing-unknown" "$(prgate_review_model "$Tstate" t-asrun9 nohead)" "unknown"

# 23c. G1 pr-merge gate: red / pending / empty rollup refused (exit 1, named).
export FAKE_SHA="deadbeef"
g1_ci_case() { # <pr> <rollup-json> <want-pattern> <tag>
  printf '%s' "$NONE_YET" >"$FAKE_DIR/body-$1"
  printf 'dev' >"$FAKE_DIR/base-$1"
  printf '%s' "$2" >"$FAKE_DIR/rollup-$1"
  : >"$FAKE_LOG"
  set +e
  out="$(main_pr_merge o/r "$1" 2>&1)"; code=$?
  set -e
  check "merge-g1-ci-$4-refused" "$code" "1"
  case "$out" in *"CI not green"*) check "merge-g1-ci-$4-message" "yes" "yes" ;; *) check "merge-g1-ci-$4-message" "$out" "*CI not green*" ;; esac
  case "$out" in *"$3"*) check "merge-g1-ci-$4-rollup-named" "yes" "yes" ;; *) check "merge-g1-ci-$4-rollup-named" "$out" "$3" ;; esac
  if grep -q "pr merge" "$FAKE_LOG"; then check "merge-g1-ci-$4-no-merge" "merged" "not-merged"; else check "merge-g1-ci-$4-no-merge" "yes" "yes"; fi
  rm -f "$FAKE_DIR/rollup-$1"
}
g1_ci_case 301 '[{"conclusion":"FAILURE"}]' 'statusCheckRollup: FAILURE' red
g1_ci_case 302 '[{"status":"IN_PROGRESS","conclusion":null},{"conclusion":"SUCCESS"}]' 'statusCheckRollup: IN_PROGRESS' pending
g1_ci_case 303 '[]' 'statusCheckRollup: empty/missing' empty

# 23d. G1: outcome row missing entirely (file moved away) refused.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-304"
printf 'dev' >"$FAKE_DIR/base-304"
mv "$Tstate/review-outcomes.tsv" "$Tstate/review-outcomes.tsv.bak"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 304 2>&1)"; code=$?
set -e
mv "$Tstate/review-outcomes.tsv.bak" "$Tstate/review-outcomes.tsv"
check "merge-g1-outcome-missing-refused" "$code" "1"
case "$out" in *"no ok review outcome"*) check "merge-g1-outcome-missing-message" "yes" "yes" ;; *) check "merge-g1-outcome-missing-message" "$out" "*no ok review outcome*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-g1-outcome-missing-no-merge" "merged" "not-merged"; else check "merge-g1-outcome-missing-no-merge" "yes" "yes"; fi

# 23e. G1: outcome exists for another head (head mismatch) refused.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-305"
printf 'dev' >"$FAKE_DIR/base-305"
printf 'mismatch305\n' >"$FAKE_DIR/sha-305"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 305 2>&1)"; code=$?
set -e
check "merge-g1-outcome-head-mismatch-refused" "$code" "1"
case "$out" in *"mismatch305"*) check "merge-g1-outcome-head-mismatch-message" "yes" "yes" ;; *) check "merge-g1-outcome-head-mismatch-message" "$out" "*mismatch305*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-g1-outcome-head-mismatch-no-merge" "merged" "not-merged"; else check "merge-g1-outcome-head-mismatch-no-merge" "yes" "yes"; fi

# 23f. G1: stamped reviewer model comes from the outcome row (fallback lane
# wins over the default lane file when no --reviewer-model is passed), and a
# matching explicit model is accepted.
# trevf1 dispatch rows were dropped by the line-1013 log rewrite; re-append.
printf '1700000030\t2026-01-01T00:00:30Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\ttrevf1\tbuild\t\tsvc-a\t%s\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700000031\t2026-01-01T00:00:31Z\treview-fallback\tplan\tnvidia/minimaxai/minimax-m3.1-flash\tthinking\ttrevf1\treview\t\n' >>"$Tstate/dispatch-log.tsv"
TREV_BODY='body

## Agents & models

- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor
- Role: build
- Reviewer: none yet
- Ticket: trevf1
'
printf '%s' "$TREV_BODY" >"$FAKE_DIR/body-308"
printf 'dev' >"$FAKE_DIR/base-308"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 308 2>&1)"; code=$?
set -e
check "merge-g1-outcome-stamp-exit" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-308")" in
  *"Reviewer: opencode / plan / nvidia/minimaxai/minimax-m3.1-flash"*) check "merge-g1-outcome-stamp-model" "yes" "yes" ;;
  *) check "merge-g1-outcome-stamp-model" "$(cat "$FAKE_DIR/edited-body-308")" "*nvidia/minimaxai/minimax-m3.1-flash*" ;;
esac
printf '%s' "$TREV_BODY" >"$FAKE_DIR/body-309"
printf 'dev' >"$FAKE_DIR/base-309"
set +e
out="$(main_pr_merge o/r 309 --reviewer-agent plan --reviewer-model nvidia/minimaxai/minimax-m3.1-flash 2>&1)"; code=$?
set -e
check "merge-g1-outcome-matching-arg-ok" "$code" "0"

# 23g. G1: explicit --reviewer-model disagreeing with the outcome row refused,
# naming both models (fallback outcome model is authoritative).
printf '%s' "$TREV_BODY" >"$FAKE_DIR/body-310"
printf 'dev' >"$FAKE_DIR/base-310"
: >"$FAKE_LOG"
set +e
out="$(main_pr_merge o/r 310 --reviewer-agent plan --reviewer-model opencode-go/glm-5.3-flash 2>&1)"; code=$?
set -e
check "merge-g1-model-mismatch-refused" "$code" "1"
case "$out" in *"disagrees with stamped reviewer model"*) check "merge-g1-model-mismatch-message" "yes" "yes" ;; *) check "merge-g1-model-mismatch-message" "$out" "*disagrees*" ;; esac
case "$out" in *"opencode-go/glm-5.3-flash"*"nvidia/minimaxai/minimax-m3.1-flash"*) check "merge-g1-model-mismatch-names-both" "yes" "yes" ;; *) check "merge-g1-model-mismatch-names-both" "$out" "*both models*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-g1-model-mismatch-no-merge" "merged" "not-merged"; else check "merge-g1-model-mismatch-no-merge" "yes" "yes"; fi

# 23h. G1: SKIPPED/NEUTRAL conclusions and a SUCCESS StatusContext count green.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-311"
printf 'dev' >"$FAKE_DIR/base-311"
printf '%s' '[{"conclusion":"SKIPPED"},{"conclusion":"NEUTRAL"},{"__typename":"StatusContext","state":"SUCCESS"}]' >"$FAKE_DIR/rollup-311"
set +e
out="$(main_pr_merge o/r 311 2>&1)"; code=$?
set -e
check "merge-g1-skipped-neutral-green" "$code" "0"
rm -f "$FAKE_DIR/rollup-311"

# 23h2. S2 named required checks: PR_MERGE_REQUIRED_CHECKS contexts must
# be present SUCCESS (SKIPPED/absent refuse); unset keeps legacy SKIPPED
# green; whitespace/empty entries trimmed; workspace.conf commented form
# read via conf_value (PR_GATE_WORKSPACE_CONF seam).
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-321"
printf 'dev' >"$FAKE_DIR/base-321"
printf '%s' '[{"name":"required-ci","conclusion":"SKIPPED"},{"name":"other","conclusion":"SUCCESS"}]' >"$FAKE_DIR/rollup-321"
: >"$FAKE_LOG"
set +e
out="$(PR_MERGE_REQUIRED_CHECKS='required-ci' main_pr_merge o/r 321 2>&1)"; code=$?
set -e
check "named-required-skipped-refused" "$code" "1"
case "$out" in *"CI not green"*) check "named-required-skipped-message" "yes" "yes" ;; *) check "named-required-skipped-message" "$out" "*CI not green*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "named-required-skipped-no-merge" "merged" "not-merged"; else check "named-required-skipped-no-merge" "yes" "yes"; fi
rm -f "$FAKE_DIR/rollup-321"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-322"
printf 'dev' >"$FAKE_DIR/base-322"
printf '%s' '[{"name":"required-ci","conclusion":"SUCCESS"},{"name":"other","conclusion":"SKIPPED"}]' >"$FAKE_DIR/rollup-322"
set +e
out="$(PR_MERGE_REQUIRED_CHECKS=' required-ci , , ' main_pr_merge o/r 322 2>&1)"; code=$?
set -e
check "named-required-success-pass-trimmed" "$code" "0"
rm -f "$FAKE_DIR/rollup-322"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-323"
printf 'dev' >"$FAKE_DIR/base-323"
printf '%s' '[{"name":"required-ci","conclusion":"SKIPPED"}]' >"$FAKE_DIR/rollup-323"
set +e
out="$(unset PR_MERGE_REQUIRED_CHECKS; main_pr_merge o/r 323 2>&1)"; code=$?
set -e
check "unnamed-legacy-skipped-pass" "$code" "0"
rm -f "$FAKE_DIR/rollup-323"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-324"
printf 'dev' >"$FAKE_DIR/base-324"
printf '%s' '[{"name":"other","conclusion":"SUCCESS"}]' >"$FAKE_DIR/rollup-324"
set +e
out="$(PR_MERGE_REQUIRED_CHECKS='required-ci' main_pr_merge o/r 324 2>&1)"; code=$?
set -e
check "named-required-absent-refused" "$code" "1"
rm -f "$FAKE_DIR/rollup-324"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-325"
printf 'dev' >"$FAKE_DIR/base-325"
printf '%s' '[{"name":"file-ci","conclusion":"SKIPPED"}]' >"$FAKE_DIR/rollup-325"
printf '# PR_MERGE_REQUIRED_CHECKS=file-ci\n' >"$Tworking/prgate-test.conf"
set +e
out="$(unset PR_MERGE_REQUIRED_CHECKS; PR_GATE_WORKSPACE_CONF="$Tworking/prgate-test.conf" main_pr_merge o/r 325 2>&1)"; code=$?
set -e
check "named-required-conf-file-skipped-refused" "$code" "1"
rm -f "$FAKE_DIR/rollup-325"
# 23h3. Set-but-empty/whitespace env falls back to conf (treated as unset):
# conf requires file-ci, rollup SKIPPED -> refuse (both spellings).
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-326"
printf 'dev' >"$FAKE_DIR/base-326"
printf '%s' '[{"name":"file-ci","conclusion":"SKIPPED"}]' >"$FAKE_DIR/rollup-326"
set +e
out="$(PR_MERGE_REQUIRED_CHECKS='' PR_GATE_WORKSPACE_CONF="$Tworking/prgate-test.conf" main_pr_merge o/r 326 2>&1)"; code=$?
set -e
check "named-required-empty-env-falls-back-conf-refused" "$code" "1"
rm -f "$FAKE_DIR/rollup-326"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-327"
printf 'dev' >"$FAKE_DIR/base-327"
printf '%s' '[{"name":"file-ci","conclusion":"SKIPPED"}]' >"$FAKE_DIR/rollup-327"
set +e
out="$(PR_MERGE_REQUIRED_CHECKS='   ' PR_GATE_WORKSPACE_CONF="$Tworking/prgate-test.conf" main_pr_merge o/r 327 2>&1)"; code=$?
set -e
check "named-required-ws-env-falls-back-conf-refused" "$code" "1"
rm -f "$FAKE_DIR/rollup-327"

# 23i. S3 state-env gating (production-path outcomes state-dir): WITHOUT
# ROLE_SCOPE_ALLOW_TESTS, an OPENCODE_EXEC_STATE=<alt> outcome row is NOT
# honored (outcomes resolve to the default dir, which here has no ok
# row -> refuse); WITH the flag the alt-state row is found and stamps
# the merge. Dispatch-log resolution is role_state_dir either way, so
# the real default state files are backed up and restored around both
# runs; the alt dir also gets a dispatch-log copy for the flagged run.
_prod_default_state="$(cd "$HERE/.." && pwd -P)/.opencode-exec"
_prod_bak="$Tworking/prod-default-backup"
_prod_dir_existed=0; if [ -d "$_prod_default_state" ]; then _prod_dir_existed=1; fi
_prod_restored=0
_prod_had_dispatch=0; _prod_had_outcomes=0
mkdir -p "$_prod_bak"
if [ -f "$_prod_default_state/dispatch-log.tsv" ]; then _prod_had_dispatch=1; cp "$_prod_default_state/dispatch-log.tsv" "$_prod_bak/dispatch-log.tsv"; fi
if [ -f "$_prod_default_state/review-outcomes.tsv" ]; then _prod_had_outcomes=1; cp "$_prod_default_state/review-outcomes.tsv" "$_prod_bak/review-outcomes.tsv"; fi
_prod_restore() {
  if [ "$_prod_restored" = "1" ]; then return 0; fi
  _prod_restored=1
  if [ "$_prod_had_dispatch" = "1" ]; then
    if [ -f "$_prod_bak/dispatch-log.tsv" ]; then mkdir -p "$_prod_default_state"; cp "$_prod_bak/dispatch-log.tsv" "$_prod_default_state/dispatch-log.tsv"; fi
  else rm -f "$_prod_default_state/dispatch-log.tsv"; fi
  if [ "$_prod_had_outcomes" = "1" ]; then
    if [ -f "$_prod_bak/review-outcomes.tsv" ]; then mkdir -p "$_prod_default_state"; cp "$_prod_bak/review-outcomes.tsv" "$_prod_default_state/review-outcomes.tsv"; fi
  else rm -f "$_prod_default_state/review-outcomes.tsv"; fi
  if [ "$_prod_dir_existed" != "1" ] && [ -d "$_prod_default_state" ] && [ -z "$(ls -A "$_prod_default_state" 2>/dev/null)" ]; then rmdir "$_prod_default_state" || :; fi
}
trap '_prod_restore; rm -rf "$Tworking"' EXIT INT TERM
mkdir -p "$_prod_default_state"
cp "$Tstate/dispatch-log.tsv" "$_prod_default_state/dispatch-log.tsv"
printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\n' >"$_prod_default_state/review-outcomes.tsv"
_alt_outcomes="$Tworking/alt-outcomes"; mkdir -p "$_alt_outcomes"
printf 'ts_epoch\tts_iso\tticket\thead_sha\toutcome\tmodel\tlane\n' >"$_alt_outcomes/review-outcomes.tsv"
printf '1700000041\t2026-01-01T00:00:41Z\tt1\tdeadbeef\tok\topencode-go/claude-haiku-5-5\treview\n' >>"$_alt_outcomes/review-outcomes.tsv"
cp "$Tstate/dispatch-log.tsv" "$_alt_outcomes/dispatch-log.tsv"
cp "$Tstate/dispatch-outcomes.tsv" "$_alt_outcomes/dispatch-outcomes.tsv"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-312"
printf 'dev' >"$FAKE_DIR/base-312"
: >"$FAKE_LOG"
set +e
out="$(unset ROLE_SCOPE_ALLOW_TESTS; export OPENCODE_EXEC_STATE="$_alt_outcomes"; main_pr_merge o/r 312 2>&1)"; code=$?
set -e
check "merge-prod-outcomes-alt-ignored-without-flag" "$code" "1"
case "$out" in *"no ok review outcome"*) check "merge-prod-outcomes-alt-ignored-msg" "yes" "yes" ;; *) check "merge-prod-outcomes-alt-ignored-msg" "$out" "*no ok review outcome*" ;; esac
if grep -q "pr merge" "$FAKE_LOG"; then check "merge-prod-outcomes-alt-no-merge-without-flag" "merged" "not-merged"; else check "merge-prod-outcomes-alt-no-merge-without-flag" "yes" "yes"; fi
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-313"
printf 'dev' >"$FAKE_DIR/base-313"
: >"$FAKE_LOG"
set +e
out="$(export ROLE_SCOPE_ALLOW_TESTS=1; export OPENCODE_EXEC_STATE="$_alt_outcomes"; main_pr_merge o/r 313 2>&1)"; code=$?
set -e
check "merge-test-outcomes-alt-found-with-flag" "$code" "0"
case "$(cat "$FAKE_DIR/edited-body-313")" in
  *"Reviewer: opencode / plan / opencode-go/claude-haiku-5-5"*) check "merge-test-outcomes-alt-model-stamped" "yes" "yes" ;;
  *) check "merge-test-outcomes-alt-model-stamped" "$(cat "$FAKE_DIR/edited-body-313")" "*claude-haiku-5-5*" ;;
esac
case "$(cat "$FAKE_DIR/edited-body-313")" in
  *"minimax-m3.1-flash"*) check "merge-test-outcomes-default-model-ignored" "leaked" "ignored" ;;
  *) check "merge-test-outcomes-default-model-ignored" "yes" "yes" ;;
esac
_prod_restore
rm -rf "$_alt_outcomes" "$_prod_bak"
rm -rf "$Trole"

# C4 explicit cases (sonnet-audit-2 P2-4): dispatch-log builder model
# governs the merge family check (no footer fallback for opencode
# builders; footer/log disagreement refuses). Placed last: the
# latest-row-wins case appends a shadowing t1 log row.
printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-other\n- Role: build\n- Reviewer: none yet\n- Ticket: t1\n' >"$FAKE_DIR/body-940"
printf 'dev' >"$FAKE_DIR/base-940"; printf 'deadbeef' >"$FAKE_DIR/sha-940"
set +e
out="$(main_pr_merge o/r 940 2>&1)"; code=$?
set -e
check "c4-footer-log-disagreement-rc" "$code" "1"
case "$out" in *"disagrees with dispatch-log"*) check "c4-footer-log-disagreement-named" "yes" "yes" ;; *) check "c4-footer-log-disagreement-named" "$out" "*disagrees with dispatch-log*" ;; esac
# No matching log row (9-col build row: repo key absent) -> strict refuse.
printf '1700002100\t2026-01-01T00:35:00Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt-nolog99\tbuild\t\n' >>"$Tstate/dispatch-log.tsv"
printf '1700002104\t2026-01-01T00:35:04Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\tt-nolog99\treview\t\n' >>"$Tstate/dispatch-log.tsv"
printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n- Role: build\n- Reviewer: none yet\n- Ticket: t-nolog99\n' >"$FAKE_DIR/body-941"
printf 'dev' >"$FAKE_DIR/base-941"; printf 'deadbeef' >"$FAKE_DIR/sha-941"
printf '1700002400\t2026-01-01T00:40:00Z\t%s\t%s\tok\t%s\treview\n' "t-nolog99" "deadbeef" "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700002401\t%s\to/r\t%s\t%s\t%s\tok\n' "t-nolog99" "deadbeef" "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
set +e
out="$(main_pr_merge o/r 941 2>&1)"; code=$?
set -e
check "c4-no-log-row-refused-rc" "$code" "1"
case "$out" in *"no dispatch-log builder evidence"*) check "c4-no-log-row-named" "yes" "yes" ;; *) check "c4-no-log-row-named" "$out" "*no dispatch-log builder evidence*" ;; esac
# Outcome head mismatch: no dispatch-outcomes row for this head.
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-942"
printf 'dev' >"$FAKE_DIR/base-942"; printf 'nojoin942' >"$FAKE_DIR/sha-942"
printf '1700002400\t2026-01-01T00:40:00Z\t%s\t%s\tok\t%s\treview\n' "t1" "nojoin942" "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700002401\t%s\to/r\t%s\t%s\t%s\tok\n' "t1" "nojoin942" "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
set +e
out="$(main_pr_merge o/r 942 2>&1)"; code=$?
set -e
check "c4-outcome-head-mismatch-rc" "$code" "1"
case "$out" in *"no dispatch-log builder evidence"*) check "c4-outcome-head-mismatch-named" "yes" "yes" ;; *) check "c4-outcome-head-mismatch-named" "$out" "*no dispatch-log builder evidence*" ;; esac
# Outcome rc!=0 only: head join requires rc=0.
printf '1700002101\t2026-01-01T00:35:01Z\tt1\tbuild\tsvc-a\t1\trcbad943\n' >>"$Tstate/dispatch-outcomes.tsv"
printf '%s' "$NONE_YET" >"$FAKE_DIR/body-943"
printf 'dev' >"$FAKE_DIR/base-943"; printf 'rcbad943' >"$FAKE_DIR/sha-943"
printf '1700002400\t2026-01-01T00:40:00Z\t%s\t%s\tok\t%s\treview\n' "t1" "rcbad943" "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700002401\t%s\to/r\t%s\t%s\t%s\tok\n' "t1" "rcbad943" "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
set +e
out="$(main_pr_merge o/r 943 2>&1)"; code=$?
set -e
check "c4-outcome-rc-nonzero-rc" "$code" "1"
case "$out" in *"no dispatch-log builder evidence"*) check "c4-outcome-rc-nonzero-named" "yes" "yes" ;; *) check "c4-outcome-rc-nonzero-named" "$out" "*no dispatch-log builder evidence*" ;; esac
# Repo-key mismatch: build+outcome rows exist but for another repo key.
printf '1700002102\t2026-01-01T00:35:02Z\tbuild\tbuild\topencode-go/muse-spark-1.3-contributor\t-\tt-repomx\tbuild\t\tother-svc\t%s/other-svc\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700002105\t2026-01-01T00:35:05Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\tt-repomx\treview\t\n' >>"$Tstate/dispatch-log.tsv"
printf '1700002103\t2026-01-01T00:35:03Z\tt-repomx\tbuild\tother-svc\t0\trepomx945\n' >>"$Tstate/dispatch-outcomes.tsv"
printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n- Role: build\n- Reviewer: none yet\n- Ticket: t-repomx\n' >"$FAKE_DIR/body-945"
printf 'dev' >"$FAKE_DIR/base-945"; printf 'repomx945' >"$FAKE_DIR/sha-945"
printf '1700002400\t2026-01-01T00:40:00Z\t%s\t%s\tok\t%s\treview\n' "t-repomx" "repomx945" "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700002401\t%s\to/r\t%s\t%s\t%s\tok\n' "t-repomx" "repomx945" "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
set +e
out="$(main_pr_merge o/r 945 2>&1)"; code=$?
set -e
check "c4-repo-mismatch-row-ignored-rc" "$code" "1"
case "$out" in *"no dispatch-log builder evidence"*) check "c4-repo-mismatch-named" "yes" "yes" ;; *) check "c4-repo-mismatch-named" "$out" "*no dispatch-log builder evidence*" ;; esac
# Latest-row-wins: appended t1 build row (muse-other) + matching outcome
# governs; footer edited to muse-other merges.
printf '1700002200\t2026-01-01T00:36:40Z\tbuild\tbuild\topencode-go/muse-other\t-\tt1\tbuild\t\tsvc-a\t%s\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700002201\t2026-01-01T00:36:41Z\tt1\tbuild\tsvc-a\t0\tlatest944\n' >>"$Tstate/dispatch-outcomes.tsv"
printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-other\n- Role: build\n- Reviewer: none yet\n- Ticket: t1\n' >"$FAKE_DIR/body-944"
printf 'dev' >"$FAKE_DIR/base-944"; printf 'latest944' >"$FAKE_DIR/sha-944"
printf '1700002202\t2026-01-01T00:36:42Z\tt1\tlatest944\tok\t%s\treview\n' "$(review_field model)" >>"$Tstate/review-outcomes.tsv"
printf '1700002203\tt1\to/r\tlatest944\t%s\t%s\tok\n' "$(review_field model)" "$(review_field model)" >>"$Tstate/review-model-checks.tsv"
set +e
out="$(main_pr_merge o/r 944 2>&1)"; code=$?
set -e
check "c4-latest-row-wins-merges" "$code" "0"
# Provenance log-governs (audit asymmetry): footer builder family
# differs from reviewer, but the log model (same family as reviewer)
# governs -> reviewer-same-family violation.
printf '1700002300\t2026-01-01T00:38:20Z\tbuild\tbuild\topencode-go/claude-haiku-5-5\t-\tt-c4prov\tbuild\t\tsvc-a\t%s\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700002301\t2026-01-01T00:38:21Z\treview\tplan\topencode-go/claude-haiku-5-5\thigh\tt-c4prov\treview\t\tsvc-a\t%s\t-\n' "$_svc_abs" >>"$Tstate/dispatch-log.tsv"
printf '1700002302\t2026-01-01T00:38:22Z\tt-c4prov\tbuild\tsvc-a\t0\tprov946sha\n' >>"$Tstate/dispatch-outcomes.tsv"
printf 'body\n\n## Agents & models\n\n- Builder: opencode / build / opencode-go/muse-spark-1.3-contributor\n- Role: build\n- Reviewer: opencode / plan / opencode-go/claude-haiku-5-5\n- Ticket: t-c4prov\n' >"$FAKE_DIR/body-946"
printf 'dev' >"$FAKE_DIR/base-946"; printf 'prov946sha' >"$FAKE_DIR/sha-946"
set +e
out="$(main_check_provenance o/r 946 2>&1)"; code=$?
set -e
check "c4-provenance-log-governs-rc" "$code" "1"
case "$out" in *"reviewer-same-family"*) check "c4-provenance-log-governs-named" "yes" "yes" ;; *) check "c4-provenance-log-governs-named" "$out" "*reviewer-same-family*" ;; esac

rm -rf "$Tstate"

printf '\npass=%d fail=%d\n' "$pass" "$fail"
[ "$fail" = "0" ]
