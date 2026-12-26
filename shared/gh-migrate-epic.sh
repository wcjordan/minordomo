#!/usr/bin/env bash
# Lazily migrates a beads epic to GH tracking.
# Usage: gh-migrate-epic.sh <beads-story-id>
# Reads the GH issue URL from the Story bead description, ensures pipeline labels exist,
# applies pipeline-ingested and state:planning if not already present, and prints the EPIC_KEY.
# Idempotent: re-derives and prints EPIC_KEY without re-labelling if already ingested.

set -euo pipefail

SHARED="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

beads_story_id="${1:?Usage: gh-migrate-epic.sh <beads-story-id>}"

# 1. Find GH issue URL from the Story bead description.
story_json=$(bd show "$beads_story_id" --json)
description=$(echo "$story_json" | python3 -c "
import json, sys
t = json.load(sys.stdin)
print(t[0].get('description', ''))
")
gh_url=$(echo "$description" | grep -oE 'https://github\.com/[^/]+/[^/]+/issues/[0-9]+' | head -1 || true)

if [[ -z "$gh_url" ]]; then
    echo "ERROR: no GH issue URL found in Story bead $beads_story_id" >&2
    exit 1
fi

# Parse repo name and issue number from the URL.
# URL format: https://github.com/<org>/<repo>/issues/<number>
repo=$(echo "$gh_url" | sed 's|https://github\.com/[^/]*/||; s|/issues/.*||')
issue_number=$(echo "$gh_url" | grep -oE '[0-9]+$')

# 2. Ensure pipeline labels exist on the repo.
"$SHARED/ensure-gh-labels.sh" "$repo"

# 3. Fetch current labels to check if already migrated (idempotent check).
issue_data=$(gh api "repos/wcjordan/$repo/issues/$issue_number")
already_ingested=$(echo "$issue_data" | python3 -c "
import json, sys
labels = json.load(sys.stdin).get('labels', [])
print('yes' if any(l['name'] == 'pipeline-ingested' for l in labels) else 'no')
")
issue_title=$(echo "$issue_data" | python3 -c "import json,sys; print(json.load(sys.stdin).get('title',''))")

if [[ "$already_ingested" == "yes" ]]; then
    # Already migrated — just re-derive and print the EPIC_KEY.
    "$SHARED/gh-epic-key.sh" "$repo" "$issue_number" "$issue_title"
    exit 0
fi

# 4. Apply pipeline labels.
"$SHARED/gh-state-label.sh" set "$repo" "$issue_number" pipeline-ingested
"$SHARED/gh-state-label.sh" set "$repo" "$issue_number" state:planning

# 5. Output the EPIC_KEY.
"$SHARED/gh-epic-key.sh" "$repo" "$issue_number" "$issue_title"
