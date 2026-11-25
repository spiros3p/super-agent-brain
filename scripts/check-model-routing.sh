#!/usr/bin/env bash
# Validate model routing files for both seats. Fails on stale effort values,
# retired models, illegal lanes, or a same-family default reviewer.
set -euo pipefail
cd "$(dirname "$0")/.."

bad=0
err() {
  echo "$*" >&2
  bad=1
}

# dsh patches: reasoningEffort must be one dsh can persist/replay.
if rg -n 'reasoningEffort:\s*(null|~)\s*$' dsh/models; then
  err "dsh model patch uses null reasoningEffort; omit the field instead"
fi
if rg -n 'reasoningEffort:\s*\S+' dsh/models | rg -v 'reasoningEffort:\s*(low|medium|high|xhigh|max)$'; then
  err "dsh model patch uses an unsupported reasoningEffort"
fi

CUSTOM_PROVIDERS="${ALLOWED_PROVIDERS:-$(awk -F= '/^[[:space:]]*#[[:space:]]*ALLOWED_PROVIDERS=/{gsub(/^[[:space:]]+|[[:space:]]+$/,"",$2); if($2!="") print $2}' scripts/workspace.conf 2>/dev/null | tail -n1)}"
provider_allowed() {
  local p="$1"
  case "$p" in
    opencode-go|nvidia) return 0 ;;
  esac
  if [ -n "$CUSTOM_PROVIDERS" ]; then
    case ",$CUSTOM_PROVIDERS," in
      *",$p,"*) return 0 ;;
    esac
  fi
  return 1
}
model_provider_allowed() {
  local m="$1" p="${1%%/*}"
  case "$m" in
    opencode-go/*|nvidia/*|opencode/deepseek-v4.1-flash-free) return 0 ;;
  esac
  if [ -n "$CUSTOM_PROVIDERS" ]; then
    case ",$CUSTOM_PROVIDERS," in
      *",$p,"*|*",$m,"*) return 0 ;;
    esac
  fi
  return 1
}

# dsh patches: provider and model must be one of the allowed routes.
for f in dsh/models/*.yml; do
  [ -e "$f" ] || continue
  provider=$(sed -n 's/^[[:space:]]*provider:[[:space:]]*//p' "$f" | head -n1)
  model=$(sed -n 's/^[[:space:]]*model:[[:space:]]*//p' "$f" | head -n1)
  [ -n "$provider" ] || err "$f: missing provider"
  [ -n "$model" ] || err "$f: missing model"
  if ! provider_allowed "$provider"; then
    err "$f: provider not allowed: $provider"
  fi
  case "$model" in
    *glm-5.3*) err "$f: GLM-5.3 is retired; use minimax-m3.1-flash" ;;
  esac
done

# opencode lanes: agent, model, variant, and retired-model rules.
for f in opencode/models/*.json; do
  [ -e "$f" ] || continue
  if ! jq -e . "$f" >/dev/null 2>&1; then
    err "$f: invalid JSON"
    continue
  fi
  agent=$(jq -r '.agent // empty' "$f")
  model=$(jq -r '.model // empty' "$f")
  variant=$(jq -r '.variant // empty' "$f")

  case "$agent" in
    build|plan) ;;
    *) err "$f: agent must be build or plan (got '$agent')" ;;
  esac
  [ -n "$model" ] || err "$f: missing model"
  [[ "$model" == */* ]] || err "$f: model must be provider/model"
  [[ "$model" != *"#"* ]] || err "$f: model must not contain #variant"
  if ! model_provider_allowed "$model"; then
    err "$f: model provider not allowed: $model"
  fi
  case "$model" in
    *glm-5.3*) err "$f: GLM-5.3 is retired; use minimax-m3.1-flash" ;;
  esac
  case "$variant" in
    *"#"*) err "$f: variant must not contain #" ;;
  esac
  case "$f" in
    *review*.json)
      [ "$agent" = "plan" ] || err "$f: review lane must use the plan agent"
      ;;
  esac
done

family() {
  case "$1" in
    *muse-spark*) echo muse ;;
    *gemini*) echo google ;;
    *claude*) echo anthropic ;;
    *step-5*) echo stepfun ;;
    *minimax*) echo minimax ;;
    *deepseek*) echo deepseek ;;
    *kimi*) echo moonshot ;;
    *) echo "$1" ;;
  esac
}

if [ -f opencode/models/build.json ] && [ -f opencode/models/review.json ]; then
  b=$(family "$(jq -r '.model' opencode/models/build.json)")
  r=$(family "$(jq -r '.model' opencode/models/review.json)")
  [ "$b" != "$r" ] || err "default reviewer is the same family as the builder ($b); pick another rung"
fi

[ "$bad" -eq 0 ] || exit 1
echo "model routing OK"
