#!/usr/bin/env bash
# Verify the most recent body edit of a GH issue was made by an allowed user.
# Usage: gh-verify-trusted-edit.sh <repo> <issue-number>
# Exits 0 if the body was never edited, the last editor is in allowed_gh_users, or an allowed user
# has accepted the edit by removing the state:blocked-untrusted-edit label after it was made.
# Otherwise exits 1, and applies that label and posts a comment unless the label is already there.
# Exits 2, changing nothing, if GitHub could not be read.
#
# Uses GraphQL because REST does not expose body edits: there is no such issue event. GraphQL is
# blocked in Claude cloud sessions, so this only works from Jenkins jobs.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: gh-verify-trusted-edit.sh <repo> <issue-number>" >&2
    exit 2
fi

REPO="$1"
ISSUE_NUMBER="$2"
LABEL="state:blocked-untrusted-edit"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Prints "ok" if the login is allowed. App accounts may carry a [bot] suffix the config leaves out.
is_allowed() {
    python3 -c "
import sys, yaml
with open(sys.argv[1]) as f:
    allowed = yaml.safe_load(f)['allowed_gh_users']
print('ok' if sys.argv[2].removesuffix('[bot]') in allowed else 'no')
" "${SCRIPT_DIR}/config.yaml" "$1"
}

# shellcheck disable=SC2016  # $repo and $number are GraphQL variables
EDIT_JSON=$(gh api graphql -f repo="$REPO" -F number="$ISSUE_NUMBER" -f query='
    query($repo: String!, $number: Int!) {
        repository(owner: "wcjordan", name: $repo) {
            issue(number: $number) { lastEditedAt editor { login } }
        }
    }') || exit 2
{ read -r EDITED_AT; read -r EDITOR_LOGIN; } < <(python3 -c "
import json, sys
issue = json.load(sys.stdin)['data']['repository']['issue']
print(issue['lastEditedAt'] or 'never')
print((issue['editor'] or {}).get('login') or 'unknown')
" <<< "$EDIT_JSON") || { echo "ERROR: unexpected GraphQL response for ${REPO}#${ISSUE_NUMBER}" >&2; exit 2; }

[ "$EDITED_AT" = "never" ] && exit 0
[ "$(is_allowed "$EDITOR_LOGIN")" = "ok" ] && exit 0

# An allowed user accepts an edit by removing the label after it.
EVENTS=$(gh api "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/timeline?per_page=100" --paginate \
    --jq '.[] | select(.event == "unlabeled" and .label.name == "'"$LABEL"'") | "\(.created_at) \(.actor.login)"') \
    || exit 2
while read -r removed_at actor; do
    if [[ -n "$removed_at" && "$removed_at" > "$EDITED_AT" && "$(is_allowed "$actor")" == "ok" ]]; then
        exit 0
    fi
done <<< "$EVENTS"

if [ "${MAJORDOMO_DRY_RUN:-}" != "1" ]; then
    if ! "${SCRIPT_DIR}/gh-state-label.sh" has "$REPO" "$ISSUE_NUMBER" "$LABEL"; then
        "${SCRIPT_DIR}/gh-state-label.sh" set "$REPO" "$ISSUE_NUMBER" "$LABEL"
        gh api --method POST "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}/comments" \
            -f "body=Pipeline paused: the issue body was last edited by **${EDITOR_LOGIN}**, who is not in the list of allowed pipeline users. An allowed user should review the edit, correct the body if needed, and then remove the \`${LABEL}\` label to accept it and resume the pipeline." \
            > /dev/null
    fi
fi
echo "ERROR: Issue body was last edited by non-allowed user '${EDITOR_LOGIN}'" >&2
exit 1
