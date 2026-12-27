#!/usr/bin/env bash
# Report the state of an epic's plan PR: a PR from a task/ branch into feature/<epic_key>.
# Matching on the base branch finds the PR whatever the task branch is called, including plan PRs
# opened under a beads ID before the epic was migrated.
# Usage: plan-pr-state.sh <repo> <epic_key>
# Output (stdout): merged, open or none (a PR closed without merging counts as none).
# Exits non-zero if the PR list cannot be read.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: plan-pr-state.sh <repo> <epic_key>" >&2
    exit 2
fi

PRS=$(gh api "/repos/wcjordan/$1/pulls?base=feature/$2&state=all&per_page=100" --paginate \
    --jq '.[] | select(.head.ref | startswith("task/")) | if .merged_at then "merged" else .state end')

if grep -qx merged <<< "$PRS"; then
    echo merged
elif grep -qx open <<< "$PRS"; then
    echo open
else
    echo none
fi
