#!/usr/bin/env bash
# Return issues to state:planning when their planning session ended without a plan PR.
# A session cannot do this itself: state labels are only changed by the pipeline's own jobs.
# Looks at issues in state:plan-awaiting-review that have no open or merged plan PR, and requeues if:
#   - the session asked questions: needs-input is set, or was set after the session started and has
#     since been removed by a human (Majordomo won't plan the issue while needs-input is set); or
#   - the session started over 12 hours ago, so it must have crashed. Also posts a comment.
# Run from majordomo/Jenkinsfile before check-work-needed.py.
# Usage: requeue-planning.sh
# Exits 1 if any issue could not be checked; the others are still processed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LABEL="state:plan-awaiting-review"
FAILED=0

check_issue() {
    local repo="$1" number="$2" key="$3" needs_input="$4"
    local pr_state events reason

    pr_state=$("${SCRIPT_DIR}/plan-pr-state.sh" "$repo" "$key") || return 1
    [ "$pr_state" = "none" ] || return 0

    events=$(gh api "/repos/wcjordan/${repo}/issues/${number}/timeline?per_page=100" --paginate \
        --jq '.[] | select(.event == "labeled") | "\(.created_at) \(.label.name)"') || return 1
    reason=$(python3 -c "
import sys
from datetime import datetime, timedelta, timezone
label, needs_input = sys.argv[1:]
latest = {}
for line in sys.stdin.read().splitlines():
    created_at, name = line.split(' ', 1)
    latest[name] = max(created_at, latest.get(name, ''))
started = latest.get(label, '')
if needs_input == 'True' or (started and latest.get('needs-input', '') > started):
    print('questions')
elif started:
    age = datetime.now(timezone.utc) - datetime.fromisoformat(started.replace('Z', '+00:00'))
    if age > timedelta(hours=12):
        print('stale')
" "$LABEL" "$needs_input" <<< "$events") || return 1
    [ -n "$reason" ] || return 0

    # Add the new label first, so a failure in between never leaves the issue without a state.
    "${SCRIPT_DIR}/gh-state-label.sh" set "$repo" "$number" state:planning || return 1
    "${SCRIPT_DIR}/gh-state-label.sh" remove "$repo" "$number" "$LABEL" || return 1
    if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then
        echo "Would requeue ${repo}#${number} for planning (${reason})"
    else
        echo "Requeued ${repo}#${number} for planning (${reason})"
    fi

    if [ "$reason" = "stale" ] && [ "${MAJORDOMO_DRY_RUN:-}" != "1" ]; then
        gh api --method POST "/repos/wcjordan/${repo}/issues/${number}/comments" \
            -f "body=The planning session started over 12 hours ago and has not opened a plan PR, so it probably crashed. Majordomo will start a new one." \
            > /dev/null || echo "WARN: could not comment on ${repo}#${number}" >&2
    fi
}

REPOS=$(python3 -c "
import sys, yaml
with open(sys.argv[1]) as f:
    print('\n'.join(p['repo'] for p in yaml.safe_load(f)['projects']))
" "${SCRIPT_DIR}/config.yaml")

for repo in $REPOS; do
    if ! EPICS=$("${SCRIPT_DIR}/gh-list-epics.sh" "$repo" "$LABEL" \
            | python3 -c "
import json, sys
for e in json.load(sys.stdin):
    print(e['number'], e['epic_key'], e['needs_input'])"); then
        echo "ERROR: could not list planning issues in ${repo}" >&2
        FAILED=1
        continue
    fi
    while read -r number key needs_input; do
        [ -n "$number" ] || continue
        # stdin is the list of issues, so keep the commands inside from reading it.
        check_issue "$repo" "$number" "$key" "$needs_input" < /dev/null || {
            echo "ERROR: could not check planning of ${repo}#${number}" >&2
            FAILED=1
        }
    done <<< "$EPICS"
done

exit "$FAILED"
