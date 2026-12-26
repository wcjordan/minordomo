#!/usr/bin/env bash
# Verify the most recent body edit of a GH issue was made by an allowed user.
# Usage: gh-verify-trusted-edit.sh <repo> <issue-number>
# Exits 0 if no body edit exists or the last body edit was by an allowed user.
# Exits 1 if a non-allowed user made the most recent body edit; also applies
# state:blocked-untrusted-edit label and posts a comment explaining the situation.
# Note: timeline event type for body edits is assumed to be "body_edited" per GitHub's
# timeline API; integration testing may require adjustment if the actual event name differs.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: gh-verify-trusted-edit.sh <repo> <issue-number>" >&2
    exit 2
fi

REPO="$1"
ISSUE_NUMBER="$2"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${SCRIPT_DIR}/config.yaml"

TIMELINE_JSON=$(gh api "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/timeline" \
    -H "Accept: application/vnd.github+json")

RESULT=$(echo "$TIMELINE_JSON" | python3 -c "
import json, sys, yaml

with open(sys.argv[1]) as f:
    allowed = set(yaml.safe_load(f)['allowed_gh_users'])

events = json.load(sys.stdin)
# Find the most recent body_edited event
last_edit = None
for event in events:
    if event.get('event') == 'body_edited':
        last_edit = event

if last_edit is None:
    print('ok')
    sys.exit(0)

actor = (last_edit.get('actor') or last_edit.get('user') or {}).get('login', '')
if actor in allowed:
    print('ok')
    sys.exit(0)
else:
    print(actor)
    sys.exit(1)
" "$CONFIG") && VERIFY_EXIT=0 || VERIFY_EXIT=$?

if [ "$VERIFY_EXIT" -ne 0 ]; then
    ACTOR="$RESULT"
    "${SCRIPT_DIR}/gh-state-label.sh" set "$REPO" "$ISSUE_NUMBER" "state:blocked-untrusted-edit"
    gh api --method POST "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/comments" \
        -f "body=Pipeline paused: the issue body was last edited by **${ACTOR}**, who is not in the list of allowed pipeline users. Please review the edit and, if it looks correct, remove the \`state:blocked-untrusted-edit\` label to resume the pipeline." \
        > /dev/null
    echo "ERROR: Issue body was last edited by non-allowed user '${ACTOR}'" >&2
    exit 1
fi
