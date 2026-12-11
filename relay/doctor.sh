#!/usr/bin/env bash
# freeshift/relay/doctor.sh — check the setup before you leave it running all night.
# Exit 0 when everything a run needs is in place.
# shellcheck shell=bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
set +o errexit

fails=0
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fails=$((fails + 1)); }

echo "freeshift doctor"
for bin in git python3 tmux timeout flock curl; do
  if command -v "$bin" >/dev/null; then ok "$bin"; else bad "$bin is not installed"; fi
done
echo "  bash  ${BASH_VERSION} (patsub_replacement: $(shopt -q patsub_replacement 2>/dev/null && echo on || echo off/absent))"

if [[ "$SANDBOX" == "1" ]]; then
  if ! command -v docker >/dev/null; then bad "docker is not installed (or set SANDBOX=0 at your own risk)"
  elif ! docker image inspect "$SANDBOX_IMAGE" >/dev/null 2>&1; then bad "image $SANDBOX_IMAGE not built (see docker/Dockerfile.worker)"
  else ok "sandbox image $SANDBOX_IMAGE"; fi
else
  warn "SANDBOX=0: the agent runs on the host with your user's permissions"
fi

# The bug that cost a night: check the runner template resolves for real.
probe_prompt='Fix A & B; keep "quotes", $dollars and {braces}'
if rendered="$(render_runner "provider/some-model" "$probe_prompt" "/relay/prompt.md" 2>&1)"; then
  if [[ "$rendered" == *"{model"* || "$rendered" == *"{prompt"* ]]; then
    bad "runner still has a placeholder: $rendered"
  else
    ok "runner template: ${rendered:0:120}"
  fi
else
  bad "runner template: $rendered"
fi

if out="$(queue validate 2>&1)"; then ok "queue: ${out##*$'\n'}"; else bad "queue: $out"; fi

if [[ -f "$RELAY_MODELS" ]]; then
  for pool in $(queue pools); do
    n="$(models_for "$pool" | wc -l)"
    if ((n > 0)); then ok "pool '$pool': $n model(s)"; else bad "pool '$pool' has no models in $(basename "$RELAY_MODELS")"; fi
  done
else
  bad "missing $(basename "$RELAY_MODELS") (cp models.conf.example models.conf)"
fi

if [[ -f "$MARKER_FILE" ]]; then ok "this is a relay clone"; else warn "not a relay clone yet (bootstrap.sh makes one)"; fi

if [[ -n "${RELAY_TELEGRAM_TOKEN:-}" && -n "${RELAY_TELEGRAM_CHAT:-}" ]]; then ok "telegram alerts on"; else warn "telegram alerts off (optional)"; fi
for name in $SANDBOX_PASS_ENV; do
  case "$name" in *TELEGRAM*) bad "$name must not be passed into the sandbox" ;; esac
done

echo
if ((fails)); then echo "$fails problem(s) found"; exit 1; fi
echo "ready"
