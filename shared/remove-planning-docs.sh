#!/usr/bin/env bash
# Delete an epic's spec doc and research directory from its feature branch, then push the branch.
# Also pushes any commits already made in the clone, such as general doc updates.
# Usage: shared/remove-planning-docs.sh <clone_dir> <epic_key>
# The clone must have feature/<epic_key> checked out. Safe to re-run.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: remove-planning-docs.sh <clone_dir> <epic_key>" >&2
    exit 2
fi

cd "$1"
epic_key="$2"

if [ "$(git branch --show-current)" != "feature/${epic_key}" ]; then
    echo "remove-planning-docs: feature/${epic_key} is not checked out in $1" >&2
    exit 1
fi

git rm -q -r --ignore-unmatch "docs/planning/${epic_key}-spec.md" "docs/research/${epic_key}/"
if ! git diff --cached --quiet; then
    git commit -q -m "chore: remove planning docs for ${epic_key}"
fi
git push -q origin "feature/${epic_key}"
