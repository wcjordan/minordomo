#!/usr/bin/env bash
# Writes the current UTC time to the pipeline-heartbeat issue body.
# Creates the issue with labels skip and pipeline-heartbeat if none exists.
# Does nothing in a dry run. Exits non-zero if the heartbeat cannot be written.

set -euo pipefail

OWNER="wcjordan"
REPO="minordomo"
HEARTBEAT_LABEL="pipeline-heartbeat"
HEARTBEAT_BOT="jenkins-flipperkid[bot]"

if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then
    echo "DRY RUN: skipping heartbeat update" >&2
    exit 0
fi

NOW_ISO="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
BODY="This issue is the sweep job's heartbeat. The sweep updates it each time it runs.

<!-- heartbeat: ${NOW_ISO} -->"

ISSUES_JSON="$(gh api "repos/${OWNER}/${REPO}/issues?labels=${HEARTBEAT_LABEL}&state=open&per_page=10")"

ISSUE_NUMBER="$(python3 -c "
import json, sys
issues = json.loads(sys.argv[1])
bot = sys.argv[2]
for i in issues:
    login = i.get('user', {}).get('login', '')
    if login == bot:
        print(i['number'])
        sys.exit(0)
" "$ISSUES_JSON" "$HEARTBEAT_BOT")"

if [ -z "$ISSUE_NUMBER" ]; then
    echo "No open pipeline-heartbeat issue found; creating one." >&2
    RESULT="$(gh api --method POST "repos/${OWNER}/${REPO}/issues" \
        -f "title=Pipeline heartbeat" \
        -f "body=${BODY}" \
        -f "labels[]=skip" \
        -f "labels[]=${HEARTBEAT_LABEL}")"
    ISSUE_NUMBER="$(echo "$RESULT" | python3 -c "import json, sys; print(json.load(sys.stdin)['number'])")"
    echo "Created pipeline-heartbeat issue #${ISSUE_NUMBER}" >&2
else
    gh api --method PATCH "repos/${OWNER}/${REPO}/issues/${ISSUE_NUMBER}" \
        -f "body=${BODY}" > /dev/null
    echo "Updated pipeline-heartbeat issue #${ISSUE_NUMBER} at ${NOW_ISO}" >&2
fi
