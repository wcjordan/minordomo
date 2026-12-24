#!/usr/bin/env bash
# Open the epic's single draft PR (feature → base) if it does not have an open one yet.
# Usage: shared/ensure-epic-pr.sh <repo> <base_branch> <epic_key> <gh_issue_number>
# Output (stdout): the PR URL if one was created; empty if a PR was already open.
# Majordomo Step 9 rewrites the title and body and marks the PR ready once all stages are done.

set -euo pipefail

if [ "$#" -ne 4 ]; then
    echo "Usage: ensure-epic-pr.sh <repo> <base_branch> <epic_key> <gh_issue_number>" >&2
    exit 2
fi

repo="$1"
base_branch="$2"
epic_key="$3"
gh_issue_number="$4"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

STATE=$("${SCRIPT_DIR}/epic-pr-state.sh" "$repo" "$base_branch" "$epic_key" \
    | python3 -c "import json,sys; print(json.load(sys.stdin)['state'])")
if [[ "$STATE" == "in_progress" || "$STATE" == "ready" ]]; then
    exit 0
fi

ISSUE_TITLE=$(gh issue view "$gh_issue_number" --repo "wcjordan/${repo}" --json title \
    | python3 -c "import json,sys; print(json.load(sys.stdin)['title'])")

gh pr create \
    --draft \
    --repo "wcjordan/${repo}" \
    --base "$base_branch" \
    --head "feature/${epic_key}" \
    --title "$ISSUE_TITLE" \
    --body "Resolves: https://github.com/wcjordan/${repo}/issues/${gh_issue_number}

Implementation is in progress. Each stage of \`docs/planning/${epic_key}-spec.md\` is added as one commit.
Majordomo removes the planning docs, rewrites this description and marks the PR ready once every stage is done."
