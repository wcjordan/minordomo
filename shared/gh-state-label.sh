#!/usr/bin/env bash
# Manage pipeline state labels on a GH issue via REST API.
# Usage: gh-state-label.sh <action> <repo> <issue-number> <label>
# Actions:
#   set    — POST /repos/wcjordan/<repo>/issues/<number>/labels  (adds the label)
#   remove — DELETE /repos/wcjordan/<repo>/issues/<number>/labels/<label>  (removes it)
#   has    — exits 0 if label is present, 1 if not

set -euo pipefail

if [ "$#" -ne 4 ]; then
    echo "Usage: gh-state-label.sh <action> <repo> <issue-number> <label>" >&2
    exit 2
fi

ACTION="$1"
REPO="$2"
ISSUE_NUMBER="$3"
LABEL="$4"

case "$ACTION" in
    set)
        gh api --method POST "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/labels" \
            -f "labels[]=${LABEL}" > /dev/null
        ;;
    remove)
        # URL-encode the label name (handles colon in state: prefixes, etc.)
        ENCODED_LABEL=$(python3 -c "import urllib.parse, sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$LABEL")
        gh api --method DELETE "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/labels/${ENCODED_LABEL}" > /dev/null
        ;;
    has)
        LABELS_JSON=$(gh api "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/labels")
        echo "$LABELS_JSON" | python3 -c "
import json, sys
labels = json.load(sys.stdin)
names = [l['name'] for l in labels]
sys.exit(0 if sys.argv[1] in names else 1)
" "$LABEL"
        ;;
    *)
        echo "Unknown action '${ACTION}'. Expected: set, remove, has" >&2
        exit 2
        ;;
esac
