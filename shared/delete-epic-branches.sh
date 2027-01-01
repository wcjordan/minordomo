#!/usr/bin/env bash
# Delete feature/<epic_key> and all claude/<epic_key>-* branches (work and partial).
# Usage: delete-epic-branches.sh <repo> <epic_key>
# Best-effort: missing branches are fine; other failures are warnings only.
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
    # 404/422 means branch didn't exist — that's fine
    if echo "$out" | grep -qiE "404|422|not found|Reference does not exist"; then
        return 0
    fi
    echo "Warning: failed to delete ${ref} in ${repo}: ${out}" >&2
}

# Delete the feature branch
delete_ref "${feature_ref}"

# Find and delete all claude/<epic_key>-* branches
claude_refs=$(gh api "/repos/wcjordan/${repo}/git/matching-refs/${claude_prefix}" \
    --jq '.[].ref' 2>/dev/null || true)
while IFS= read -r full_ref; do
    [ -n "$full_ref" ] || continue
    # full_ref is like "refs/heads/claude/foo-bar-1-20230101120000"
    ref="${full_ref#refs/}"
    delete_ref "${ref}"
done <<< "$claude_refs"

exit 0
