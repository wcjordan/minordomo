#!/usr/bin/env bash
# Manage the stage-in-progress claim label on a GH issue.
# Usage: gh-claim-stage.sh <action> <repo> <issue-number>
# Actions:
#   claim      — applies stage-in-progress label; exits 1 (without applying) if already present
#   release    — removes stage-in-progress label (best-effort; swallows errors)
#   is-claimed — exits 0 if stage-in-progress is present, 1 otherwise
#
# Note: claim is check-then-set with a small race window; acceptable for the single-caller pipeline.

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: gh-claim-stage.sh <action> <repo> <issue-number>" >&2
    exit 2
fi

ACTION="$1"
REPO="$2"
ISSUE_NUMBER="$3"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "$ACTION" in
    claim)
        if "${SCRIPT_DIR}/gh-state-label.sh" has "$REPO" "$ISSUE_NUMBER" stage-in-progress; then
            exit 1
        fi
        "${SCRIPT_DIR}/gh-state-label.sh" set "$REPO" "$ISSUE_NUMBER" stage-in-progress
        ;;
    release)
        "${SCRIPT_DIR}/gh-state-label.sh" remove "$REPO" "$ISSUE_NUMBER" stage-in-progress || true
        ;;
    is-claimed)
        "${SCRIPT_DIR}/gh-state-label.sh" has "$REPO" "$ISSUE_NUMBER" stage-in-progress
        ;;
    *)
        echo "Unknown action '${ACTION}'. Expected: claim, release, is-claimed" >&2
        exit 2
        ;;
esac
