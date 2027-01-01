#!/usr/bin/env bash
# Ensure feature/<epic_key> exists in <repo>, creating it from <base_branch> if not.
# Usage: ensure-feature-branch.sh <repo> <base_branch> <epic_key>
# Exits 0 if the branch exists or was created, non-zero on failure.
# Honours MAJORDOMO_DRY_RUN=1.

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: ensure-feature-branch.sh <repo> <base_branch> <epic_key>" >&2
    exit 2
fi

repo="$1"
base_branch="$2"
epic_key="$3"
feature_branch="feature/${epic_key}"

if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then
    echo "[dry-run] would ensure ${feature_branch} exists in ${repo} (from ${base_branch})"
    exit 0
fi

# Check if branch already exists
if gh api "/repos/wcjordan/${repo}/git/ref/heads/${feature_branch}" >/dev/null 2>&1; then
    exit 0
fi

# Get the SHA of the base branch
base_sha=$(gh api "/repos/wcjordan/${repo}/git/ref/heads/${base_branch}" \
    --jq '.object.sha')

# Create the feature branch
gh api --method POST "/repos/wcjordan/${repo}/git/refs" \
    -f "ref=refs/heads/${feature_branch}" \
    -f "sha=${base_sha}" >/dev/null
