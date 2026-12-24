#!/usr/bin/env bash
# Report the state of an epic's single feature → base PR.
# Usage: shared/epic-pr-state.sh <repo> <base_branch> <epic_key>
# Output (stdout): JSON object {"state", "number", "url"} where state is one of:
#   none         no PR exists
#   in_progress  PR is open and not finalized: it is a draft, or the spec doc is still on the branch
#   ready        PR is open and finalized; waiting on human review
#   merged       PR was merged
#   closed       PR was closed without merging
# Exits non-zero if the PR list cannot be read.

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: epic-pr-state.sh <repo> <base_branch> <epic_key>" >&2
    exit 2
fi

repo="$1"
base_branch="$2"
epic_key="$3"

PR_JSON=$(gh pr list \
    --repo "wcjordan/${repo}" \
    --base "${base_branch}" \
    --head "feature/${epic_key}" \
    --state all \
    --json number,url,state,isDraft)

RESULT=$(echo "$PR_JSON" | python3 -c "
import json, sys
prs = json.load(sys.stdin)
rank = {'OPEN': 0, 'MERGED': 1, 'CLOSED': 2}
if not prs:
    print(json.dumps({'state': 'none', 'number': None, 'url': None}))
    sys.exit(0)
pr = min(prs, key=lambda p: rank[p['state']])
state = {'OPEN': 'in_progress' if pr.get('isDraft') else 'ready',
         'MERGED': 'merged', 'CLOSED': 'closed'}[pr['state']]
print(json.dumps({'state': state, 'number': pr['number'], 'url': pr['url']}))
")

# A PR that is not a draft but still carries the spec doc has not been finalized, e.g. a human
# marked it ready early.
if [[ "$RESULT" == *'"state": "ready"'* ]] && \
   gh api "repos/wcjordan/${repo}/contents/docs/planning/${epic_key}-spec.md?ref=feature/${epic_key}" \
       > /dev/null 2>&1; then
    RESULT="${RESULT/\"state\": \"ready\"/\"state\": \"in_progress\"}"
fi

echo "$RESULT"
