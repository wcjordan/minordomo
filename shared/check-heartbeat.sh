#!/usr/bin/env bash
# Checks the pipeline-heartbeat issue. Exits 1 if the heartbeat is over 10 hours old,
# missing, or has an unreadable timestamp. Posts one comment per outage mentioning the owner.

set -euo pipefail

OWNER="wcjordan"
REPO="minordomo"
HEARTBEAT_LABEL="pipeline-heartbeat"
HEARTBEAT_BOT="jenkins-flipperkid[bot]"
ACTIONS_BOT="github-actions[bot]"
OUTAGE_HOURS=10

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
    echo "ERROR: No open pipeline-heartbeat issue found." >&2
    exit 1
fi

ISSUE_JSON="$(gh api "repos/${OWNER}/${REPO}/issues/${ISSUE_NUMBER}")"

HEARTBEAT_RESULT="$(python3 -c "
import json, re, sys
from datetime import datetime, timezone

issue = json.loads(sys.argv[1])
outage_hours = float(sys.argv[2])
body = issue.get('body', '') or ''

m = re.search(r'<!--\s*heartbeat:\s*(\S+)\s*-->', body)
if not m:
    print('MISSING_TIME')
    sys.exit(0)

ts_str = m.group(1)
try:
    ts = datetime.fromisoformat(ts_str.replace('Z', '+00:00'))
except ValueError:
    print('MISSING_TIME')
    sys.exit(0)

now = datetime.now(timezone.utc)
age_hours = (now - ts).total_seconds() / 3600
if age_hours > outage_hours:
    print('OLD:' + ts_str)
else:
    print('OK')
" "$ISSUE_JSON" "$OUTAGE_HOURS")"

if [ "$HEARTBEAT_RESULT" = "MISSING_TIME" ]; then
    echo "ERROR: Could not read heartbeat timestamp from issue #${ISSUE_NUMBER}." >&2
    exit 1
fi

if [ "$HEARTBEAT_RESULT" = "OK" ]; then
    echo "Heartbeat is fresh." >&2
    exit 0
fi

HEARTBEAT_TS="${HEARTBEAT_RESULT#OLD:}"
echo "WARNING: Pipeline heartbeat is over ${OUTAGE_HOURS} hours old (last: ${HEARTBEAT_TS})." >&2

COMMENTS_JSON="$(gh api "repos/${OWNER}/${REPO}/issues/${ISSUE_NUMBER}/comments")"

ALREADY_COMMENTED="$(python3 -c "
import json, sys
from datetime import datetime, timezone

comments = json.loads(sys.argv[1])
heartbeat_ts = sys.argv[2]
actions_bot = sys.argv[3]

try:
    hb_dt = datetime.fromisoformat(heartbeat_ts.replace('Z', '+00:00'))
except ValueError:
    print('no')
    sys.exit(0)

for c in comments:
    login = c.get('user', {}).get('login', '')
    created = c.get('created_at', '')
    try:
        c_dt = datetime.fromisoformat(created.replace('Z', '+00:00'))
    except ValueError:
        continue
    if login == actions_bot and c_dt > hb_dt:
        print('yes')
        sys.exit(0)

print('no')
" "$COMMENTS_JSON" "$HEARTBEAT_TS" "$ACTIONS_BOT")"

if [ "$ALREADY_COMMENTED" = "yes" ]; then
    echo "Already posted an outage comment for this heartbeat period." >&2
    exit 1
fi

COMMENT_BODY="@${OWNER} The pipeline heartbeat has not been updated in over ${OUTAGE_HOURS} hours (last: \`${HEARTBEAT_TS}\`). The sweep job or Jenkins may be down."

gh api --method POST "repos/${OWNER}/${REPO}/issues/${ISSUE_NUMBER}/comments" \
    -f "body=${COMMENT_BODY}" > /dev/null

echo "Posted outage alert comment on issue #${ISSUE_NUMBER}." >&2
exit 1
