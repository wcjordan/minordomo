#!/usr/bin/env bash
# Idempotently create all pipeline labels on a target repo.
# Usage: ensure-gh-labels.sh <repo>
# Skips any label that already exists (422 already_exists). Exits non-zero on unexpected errors.

set -euo pipefail

REPO="${1:?Usage: ensure-gh-labels.sh <repo>}"

LABELS=(
    "pipeline-ingested"
    "stage-in-progress"
    "state:planning"
    "state:plan-awaiting-review"
    "state:implementing"
    "state:awaiting-final-review"
    "state:blocked-untrusted-edit"
)

for label in "${LABELS[@]}"; do
    if ! RESPONSE=$(gh api --method POST "/repos/wcjordan/${REPO}/labels" \
            -f "name=${label}" -f "color=ededed" 2>&1); then
        if echo "$RESPONSE" | python3 -c "
import json, sys
try:
    data = json.loads(sys.stdin.read())
    errors = data.get('errors', [])
    if any(e.get('code') == 'already_exists' for e in errors):
        sys.exit(0)
except Exception:
    pass
sys.exit(1)
"; then
            echo "Label '${label}' already exists, skipping" >&2
        else
            echo "ERROR: Failed to create label '${label}': ${RESPONSE}" >&2
            exit 1
        fi
    fi
done
