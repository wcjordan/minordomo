#!/usr/bin/env bash
# Delete feature/<epic_key> and all claude/<epic_key>-* branches (work and partial).
# Usage: delete-epic-branches.sh <repo> <epic_key>
# Branches that are already gone are fine, so it can be run again after a failure.
# Exits 1, with the reason on stderr, if the branches could not be listed or any deletion failed.
# Honours MAJORDOMO_DRY_RUN=1.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: delete-epic-branches.sh <repo> <epic_key>" >&2
    exit 2
fi

repo="$1"
epic_key="$2"
feature_ref="heads/feature/${epic_key}"
claude_prefix="heads/claude/${epic_key}-"

if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then
    echo "[dry-run] would delete feature/${epic_key} and claude/${epic_key}-* branches in ${repo}"
    exit 0
fi

delete_ref() {
    local ref="$1"
    local out
    if out=$(gh api --method DELETE "/repos/wcjordan/${repo}/git/refs/${ref}" 2>&1); then
        return 0
    fi
    # Match the message, not the status: GitHub also returns 422 for refusals such as ruleset violations.
    if [[ "$out" == *"Reference does not exist"* ]]; then
        return 0
    fi
    echo "ERROR: failed to delete ${ref} in ${repo}: ${out}" >&2
    return 1
}

if ! claude_refs=$(gh api "/repos/wcjordan/${repo}/git/matching-refs/${claude_prefix}?per_page=100" \
    --paginate --jq '.[].ref'); then
    echo "ERROR: failed to list claude/${epic_key}-* branches in ${repo}; nothing was deleted" >&2
    exit 1
fi

failed=0
while IFS= read -r full_ref; do
    [ -n "$full_ref" ] || continue
    # full_ref is like "refs/heads/claude/foo-bar-1-20230101120000"
    delete_ref "${full_ref#refs/}" || failed=1
done <<< "$claude_refs"

# The feature branch goes last, and only once the others are gone. If the issue was renamed, this branch
# is the only record of the epic's key (see resolve-epic-key.sh), and a retry needs the key to find the
# remaining claude/ branches.
if [ "$failed" -ne 0 ]; then
    echo "ERROR: kept feature/${epic_key} in ${repo} because a claude/ branch could not be deleted" >&2
    exit 1
fi
delete_ref "$feature_ref"
