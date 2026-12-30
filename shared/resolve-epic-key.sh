#!/usr/bin/env bash
# Print the epic key of a GH issue. The key must not change during an epic's life, because branches
# and spec paths are named after it, so an existing key always wins over one derived from the title.
# 1. "epic-key:<key>" label: an epic whose key was not derived from its title keeps its original key
# 2. An existing feature/<repo>-<slug>-<issue-number> branch: the issue may have been renamed since
# 3. Otherwise a new key derived from the title by gh-epic-key.sh
# Usage: resolve-epic-key.sh <repo> <issue-number>
# Exits non-zero if GitHub could not be read.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: resolve-epic-key.sh <repo> <issue-number>" >&2
    exit 2
fi

REPO="$1"
ISSUE_NUMBER="$2"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ISSUE_JSON=$(gh api "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}")

KEY=$(python3 -c "
import json, sys
for label in json.load(sys.stdin).get('labels', []):
    if label['name'].startswith('epic-key:'):
        print(label['name'].split(':', 1)[1])
        break
" <<< "$ISSUE_JSON")
if [ -n "$KEY" ]; then
    echo "$KEY"
    exit 0
fi

REFS=$(gh api "/repos/wcjordan/${REPO}/git/matching-refs/heads/feature/${REPO}-?per_page=100" \
    --paginate --jq '.[].ref')
KEY=$(sed -nE "s#^refs/heads/feature/(${REPO}-[a-z0-9_]*-${ISSUE_NUMBER})\$#\\1#p" <<< "$REFS" | head -n 1)
if [ -n "$KEY" ]; then
    echo "$KEY"
    exit 0
fi

TITLE=$(python3 -c "import json,sys; print(json.load(sys.stdin)['title'])" <<< "$ISSUE_JSON")
"${SCRIPT_DIR}/gh-epic-key.sh" "$REPO" "$ISSUE_NUMBER" "$TITLE"
