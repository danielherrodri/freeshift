#!/usr/bin/env bash
# freeshift/relay/publish.sh — push the relay branch and open (or update) a PR.
# Only runs when RELAY_AUTO_PR=1 or when you call it yourself.
# Hard rules: only relay/* branches, never --force, never the base branch.
# shellcheck shell=bash
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT="$(repo_root)"
BRANCH="$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)"
BASE="${RELAY_PR_BASE:-main}"

# The relay branch holds agent-written commits; push through a cleaned-up .git.
sanitize_git "$ROOT"

[[ "$BRANCH" == "$RELAY_BRANCH_PREFIX"* ]] || die "refusing to push '$BRANCH'"
[[ "$BRANCH" != "$BASE" ]] || die "refusing to push the base branch"

git -C "$ROOT" push --quiet -u origin "$BRANCH"
log "pushed $BRANCH"

if ! command -v gh >/dev/null; then
  log "gh not installed; open the PR by hand: $BRANCH -> $BASE"
  exit 0
fi

body="$(queue summary)"
if gh pr view "$BRANCH" --json number >/dev/null 2>&1; then
  log "PR already open for $BRANCH; the push updated it"
else
  (cd "$ROOT" && gh pr create --base "$BASE" --head "$BRANCH" --draft \
    --title "freeshift: $BRANCH" \
    --body "Opened by freeshift. Review before merging.

\`\`\`
$body
\`\`\`")
  log "draft PR opened: $BRANCH -> $BASE"
fi
notify "freeshift: $BRANCH pushed, PR to $BASE is ready for review"
