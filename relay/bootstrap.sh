#!/usr/bin/env bash
# freeshift/relay/bootstrap.sh — make the isolated clone the relay works in.
#
#   bash ops/relay/bootstrap.sh [--base dev] [--branch relay/v1] [--dest ../myproject-relay]
#
# The relay never touches your working checkout. It works in a separate clone,
# on its own relay/* branch, and only you merge what it produces.
# shellcheck shell=bash
set -o errexit -o nounset -o pipefail

SRC_RELAY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_ROOT="$(git -C "$SRC_RELAY_DIR" rev-parse --show-toplevel)"
REL_RELAY="${SRC_RELAY_DIR#"$SRC_ROOT"/}"

BASE="main"
BRANCH="relay/v1"
DEST="$(dirname "$SRC_ROOT")/$(basename "$SRC_ROOT")-relay"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base) BASE="$2"; shift 2 ;;
    --branch) BRANCH="$2"; shift 2 ;;
    --dest) DEST="$2"; shift 2 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 1 ;;
  esac
done

[[ "$BRANCH" == relay/* ]] || { echo "branch must start with relay/" >&2; exit 1; }
if [[ -e "$DEST" ]]; then echo "$DEST already exists; remove it or pass --dest" >&2; exit 1; fi

ORIGIN="$(git -C "$SRC_ROOT" remote get-url origin 2>/dev/null || true)"
if [[ -n "$ORIGIN" ]]; then
  git clone --quiet "$ORIGIN" "$DEST"
  git -C "$DEST" fetch --quiet origin "$BASE"
  git -C "$DEST" checkout --quiet -b "$BRANCH" "origin/$BASE"
else
  # Local-only repo (no origin): clone from the working copy.
  git clone --quiet "$SRC_ROOT" "$DEST"
  git -C "$DEST" checkout --quiet -b "$BRANCH" "$BASE"
fi

if [[ ! -d "$DEST/$REL_RELAY" ]]; then
  # The relay is not committed on the base branch yet: commit it on the relay branch only.
  echo "note: $REL_RELAY is not on $BASE; committing it on $BRANCH" >&2
  mkdir -p "$DEST/$REL_RELAY"
  (cd "$SRC_RELAY_DIR" && git ls-files --cached --others --exclude-standard -z . | tar --null -cf - -T -) |
    tar -xf - -C "$DEST/$REL_RELAY"
  git -C "$DEST" add "$REL_RELAY"
  git -C "$DEST" -c user.name=freeshift -c user.email=freeshift@localhost \
    commit --quiet -m "Add freeshift relay"
fi

# Local config (no secrets) follows the clone if you have one.
if [[ -f "$SRC_RELAY_DIR/relay.env" && ! -f "$DEST/$REL_RELAY/relay.env" ]]; then
  cp "$SRC_RELAY_DIR/relay.env" "$DEST/$REL_RELAY/relay.env"
fi

date -u +%Y-%m-%dT%H:%M:%SZ >"$DEST/$REL_RELAY/.relay-clone"
mkdir -p "$DEST/$REL_RELAY/state"

cat <<EOF
Relay clone ready:
  path:   $DEST
  branch: $BRANCH (from $BASE)
Next:
  cd $DEST
  python3 $REL_RELAY/queue.py validate
  bash $REL_RELAY/doctor.sh
  tmux new -s $(basename "$DEST")
  bash $REL_RELAY/watchdog.sh      # then Ctrl+B, D to detach
EOF
