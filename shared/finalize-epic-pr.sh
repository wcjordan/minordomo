#!/usr/bin/env bash
# Write the final title and description of an epic's feature → base PR and mark it ready for review.
# Opens the PR if none exists. Used by Majordomo Step 9.
# Usage: shared/finalize-epic-pr.sh <repo> <base_branch> <epic_key> <title> <body_file>
# Output (stdout): "ready <url>" for an existing PR, "opened <url>" for a new one.

set -euo pipefail

if [ "$#" -ne 5 ]; then
    echo "Usage: finalize-epic-pr.sh <repo> <base_branch> <epic_key> <title> <body_file>" >&2
    exit 2
fi

repo="$1"
base_branch="$2"
epic_key="$3"
title="$4"
body_file="$5"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

{ read -r STATE; read -r NUMBER; read -r URL; } < <(
    "${SCRIPT_DIR}/epic-pr-state.sh" "$repo" "$base_branch" "$epic_key" \
        | python3 -c "
import json, sys
pr = json.load(sys.stdin)
print(pr['state'], pr['number'], pr['url'], sep='\n')")

case "$STATE" in
    none)
        URL=$(gh pr create --repo "wcjordan/${repo}" --base "$base_branch" --head "feature/${epic_key}" \
            --title "$title" --body-file "$body_file")
        echo "opened ${URL}"
        ;;
    in_progress|ready)
        # REST rather than `gh pr edit`, which also queries fields that app tokens may not be able to read.
        gh api -X PATCH "repos/wcjordan/${repo}/pulls/${NUMBER}" \
            -f title="$title" -F body=@"$body_file" > /dev/null
        gh pr ready "$NUMBER" --repo "wcjordan/${repo}" >&2
        echo "ready ${URL}"
        ;;
    *)
        echo "finalize-epic-pr: PR for feature/${epic_key} is '${STATE}'; not finalizing" >&2
        exit 1
        ;;
esac
