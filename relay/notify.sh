#!/usr/bin/env bash
# freeshift/relay/notify.sh — optional Telegram alert. Silent when not configured.
#
# The token lives only in the host environment. It is never written to a file
# in the repo and never passed into the agent's container.
#   export RELAY_TELEGRAM_TOKEN=...   # from @BotFather
#   export RELAY_TELEGRAM_CHAT=...    # your chat id
# shellcheck shell=bash
set -o nounset -o pipefail

msg="${*:-ping}"
[[ -n "${RELAY_TELEGRAM_TOKEN:-}" && -n "${RELAY_TELEGRAM_CHAT:-}" ]] || exit 0

# Pass the token through a curl config on stdin so it never shows in `ps`.
printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$RELAY_TELEGRAM_TOKEN" |
  curl --silent --show-error --max-time 15 --config - \
    --data-urlencode "chat_id=${RELAY_TELEGRAM_CHAT}" \
    --data-urlencode "text=${msg:0:3500}" \
    --output /dev/null || echo "notify: telegram send failed" >&2
