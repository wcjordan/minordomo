#!/usr/bin/env bash
# Perform GitHub bookkeeping after a stage's commit is on the feature branch.
# Used by both the Jenkins worker (via publish-stage.sh) and the cloud worker.
# Usage: complete-stage.sh <repo> <base_branch> <epic_key> <issue_number> <stage_num>
# Output (stdout): one JSON line: {"pr_url": "...", "all_done": true|false|null}
#   all_done is null when the checklist could not be read after the tick; caller decides severity.
# Exits 1 if the tick failed. Releasing the claim stays with the caller.

set -euo pipefail

if [ "$#" -ne 5 ]; then
    echo "Usage: complete-stage.sh <repo> <base_branch> <epic_key> <issue_number> <stage_num>" >&2
    exit 2
fi

REPO="$1"
BASE_BRANCH="$2"
EPIC_KEY="$3"
ISSUE_NUMBER="$4"
STAGE_NUM="$5"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Step 1: Open draft PR (warning on failure, not fatal).
PR_URL=$("${SCRIPT_DIR}/ensure-epic-pr.sh" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$ISSUE_NUMBER") || {
    echo "complete-stage: WARNING: could not open the draft PR for ${EPIC_KEY}" >&2
    PR_URL=""
}

# Step 2: Tick the checklist. Exit 1 so the caller can emit tick_failed.
"${SCRIPT_DIR}/gh-checklist.sh" tick "$REPO" "$ISSUE_NUMBER" "$STAGE_NUM" >&2 || {
    python3 -c "import json,sys; print(json.dumps({'pr_url': sys.argv[1], 'all_done': False}))" "$PR_URL"
    exit 1
}

# Step 3: Check if all stages are done.
ALL_DONE=false
if ! FIRST_UNCHECKED=$("${SCRIPT_DIR}/gh-checklist.sh" first-unchecked "$REPO" "$ISSUE_NUMBER"); then
    echo "complete-stage: WARNING: could not read the checklist after ticking stage ${STAGE_NUM}" >&2
    ALL_DONE=null
elif [ -z "$FIRST_UNCHECKED" ]; then
    ALL_DONE=true
    "${SCRIPT_DIR}/gh-state-label.sh" set "$REPO" "$ISSUE_NUMBER" state:awaiting-final-review >&2 \
        || echo "complete-stage: WARNING: could not set state:awaiting-final-review for ${EPIC_KEY}" >&2
    "${SCRIPT_DIR}/gh-state-label.sh" remove "$REPO" "$ISSUE_NUMBER" state:implementing >&2 \
        || echo "complete-stage: WARNING: could not remove state:implementing for ${EPIC_KEY}" >&2
fi

python3 -c "
import json, sys
pr_url = sys.argv[1]
all_done_str = sys.argv[2]
all_done = None if all_done_str == 'null' else (all_done_str == 'true')
print(json.dumps({'pr_url': pr_url, 'all_done': all_done}))
" "$PR_URL" "$ALL_DONE"
