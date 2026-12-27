#!/usr/bin/env bash
# Check whether a stage's commit is already on its epic's feature branch.
# Supports two trailer formats:
#   Old: "Beads-Task: <beads_task_id>"   invoked as: check-stage-pushed.sh <repo> <epic_key> <beads_task_id>
#   New: "Epic-Stage: <epic_key>/<N>"    invoked as: check-stage-pushed.sh <repo> <epic_key> <stage_num>
# Both forms take 3 args; the script checks both trailer formats for each call.
# Exits 0 if the commit is there, 1 if not (or the branch does not exist), 2 if GitHub could not be read.

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: check-stage-pushed.sh <repo> <epic_key> <beads_task_id>" >&2
    exit 2
fi

ERR_FILE=$(mktemp)
trap 'rm -f "$ERR_FILE"' EXIT

if ! MESSAGES=$(gh api "repos/wcjordan/$1/commits?sha=feature/$2&per_page=100" \
        --jq '.[].commit.message' 2> "$ERR_FILE"); then
    grep -q '404' "$ERR_FILE" && exit 1
    cat "$ERR_FILE" >&2
    exit 2
fi

# Check both trailer formats: Beads-Task (old) and Epic-Stage (new).
grep -qxF "Beads-Task: $3" <<< "$MESSAGES" && exit 0
grep -qxF "Epic-Stage: $2/$3" <<< "$MESSAGES" && exit 0
exit 1
