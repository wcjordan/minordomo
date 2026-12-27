#!/usr/bin/env bash
# Derive an epic key from repo, issue number, and issue title.
# Usage: gh-epic-key.sh <repo> <issue-number> <title>
# Output: <repo>-<slug>-<issue-number>
# where slug is the title lowercased, non-alphanumeric runs replaced by _, leading/trailing _ stripped.
# Example: "replace beads" title -> minordomo-replace_beads-436

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: gh-epic-key.sh <repo> <issue-number> <title>" >&2
    exit 2
fi

REPO="$1"
ISSUE_NUMBER="$2"
TITLE="$3"

# lowercase, replace non-alphanumeric runs with _, strip leading/trailing _
slug=$(printf '%s' "$TITLE" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9]\+/_/g; s/^_//; s/_$//')

echo "${REPO}-${slug}-${ISSUE_NUMBER}"
