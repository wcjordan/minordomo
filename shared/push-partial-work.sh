#!/usr/bin/env bash
# Save a failed stage's work to partial/<epic_key>-<stage_num>-<sha>, keeping it off the feature
# branch so the epic's PR only ever contains completed stages.
# Usage (from the target repo checkout): push-partial-work.sh "<brief description>"
# Requires: EPIC_KEY, STAGE_NUM, FEATURE_BRANCH env vars
# Output (stdout): the branch pushed, or "skipped" if there was nothing to save.

set -euo pipefail

DESCRIPTION="${1:?Usage: push-partial-work.sh <brief description>}"

if [ -n "$(git status --porcelain)" ]; then
    git add -A
    git commit -q -m "[partial] ${DESCRIPTION}" >&2
fi

if [ "$(git rev-list --count "origin/${FEATURE_BRANCH}..HEAD")" -eq 0 ]; then
    echo "skipped"
    exit 0
fi

PARTIAL_BRANCH="partial/${EPIC_KEY}-${STAGE_NUM}-$(git rev-parse --short HEAD)"
git push -q origin "HEAD:refs/heads/${PARTIAL_BRANCH}" >&2
echo "$PARTIAL_BRANCH"
