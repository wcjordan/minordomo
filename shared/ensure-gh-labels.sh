#!/usr/bin/env bash
# Idempotently create all pipeline labels on a target repo.
# Usage: ensure-gh-labels.sh <repo>
# Lists the repo's labels and creates only the missing ones. Exits non-zero if either call fails.

set -euo pipefail

REPO="${1:?Usage: ensure-gh-labels.sh <repo>}"

if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then exit 0; fi

LABELS=(
    "pipeline-ingested"
    "stage-in-progress"
    "state:planning"
    "state:plan-awaiting-review"
    "state:implementing"
    "state:awaiting-final-review"
    "state:blocked-untrusted-edit"
    "backlog"
    "pipeline-failure"
    "pipeline-heartbeat"
)

EXISTING=$(gh api "/repos/wcjordan/${REPO}/labels?per_page=100" --paginate --jq '.[].name')

for label in "${LABELS[@]}"; do
    grep -qxF "$label" <<< "$EXISTING" && continue
    gh api --method POST "/repos/wcjordan/${REPO}/labels" \
        -f "name=${label}" -f "color=ededed" > /dev/null \
        || { echo "ERROR: Failed to create label '${label}' on ${REPO}" >&2; exit 1; }
done
