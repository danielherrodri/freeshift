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

# --- out of quota and agy -------------------------------------------------
LOGF="$TMP/attempt.log"
printf 'working...\nError: 429 Too Many Requests\n' > "$LOGF"
is_quota_error "$LOGF" 1 || { echo "FAIL 429 not seen as out of quota"; exit 1; }
echo "ok   429 is out of quota"
if is_quota_error "$LOGF" 124; then echo "FAIL a timeout was taken for out of quota"; exit 1; fi
echo "ok   a timeout is a real failure even when the log mentions a 429"
printf 'Traceback (most recent call last):\nSyntaxError: invalid syntax\n' > "$LOGF"
if is_quota_error "$LOGF" 1; then echo "FAIL a crash was taken for out of quota"; exit 1; fi
echo "ok   an ordinary crash is not out of quota"
for msg in "Rate limit reached" "RESOURCE_EXHAUSTED" "You exceeded your current quota" "usage limit"; do
  echo "$msg" > "$LOGF"
  is_quota_error "$LOGF" 1 || { echo "FAIL not seen as out of quota: $msg"; exit 1; }
done
echo "ok   common quota messages are recognised"

RELAY_MODELS="$TMP/models.conf"
printf 'code a/one\ncode a/two\n# agy commented\nagy neon\n' > "$RELAY_MODELS"
USE_AGY=0
check "agy lines ignored without USE_AGY" "$(models_for code | tr '\n' ' ')" "a/one a/two "
# shellcheck disable=SC2034  # read by models_for in lib.sh
USE_AGY=1
check "USE_AGY=1 puts agy first" "$(models_for code | tr '\n' ' ')" "agy:neon a/one a/two "
check "agy runner gets the bare model" "$(render_attempt agy:neon 'Fix A & B' /p)" \
  "agy -p 'Fix A & B' --model neon --dangerously-skip-permissions"
RELAY_RUNNER='opencode run -m {model} {prompt}'
check "other models keep RELAY_RUNNER" "$(render_attempt a/one hi /p)" "opencode run -m a/one hi"
printf 'code a/one\n' > "$RELAY_MODELS"
if (models_for code >/dev/null 2>&1); then echo "FAIL USE_AGY=1 without agy lines accepted"; exit 1; fi
echo "ok   USE_AGY=1 without an agy line is refused"
