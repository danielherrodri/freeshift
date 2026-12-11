#!/usr/bin/env bash
# Unit test for the two placeholder bugs that freeshift exists to avoid.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export RELAY_STATE_DIR="$TMP/state"
unset RELAY_RUNNER
# shellcheck disable=SC1091
source "$HERE/../relay/lib.sh"

check() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1"; echo "  want: $3"; echo "  got:  $2"; exit 1; fi; }

check "default runner keeps its braces" "$RELAY_RUNNER" 'opencode run -m {model} {prompt}'

out="$(render_runner 'opencode/big-pickle' 'Fix A & B' /relay/prompt.md)"
check "ampersand survives (bash 5.2 patsub_replacement)" "$out" "opencode run -m opencode/big-pickle 'Fix A & B'"

out="$(render_runner 'm' "it's \$HOME and {braces}" /p)"
eval "set -- $out"
check "quotes, dollars and braces reach the agent untouched" "$5" "it's \$HOME and {braces}"

RELAY_RUNNER='aider --model {model} --message-file {prompt_file}'
out="$(render_runner 'x/y' 'unused' '/relay/prompt.md')"
check "prompt_file placeholder" "$out" "aider --model x/y --message-file /relay/prompt.md"

RELAY_RUNNER='opencode run {prompt}'
if render_runner m p f >/dev/null 2>&1; then echo "FAIL template without {model} accepted"; exit 1; fi
echo "ok   template without {model} is rejected"
