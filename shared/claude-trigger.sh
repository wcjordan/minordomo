#!/usr/bin/env bash
# Trigger a Claude Code cloud routine for the planning agent.
# Usage: claude-trigger.sh <repo> <beads_task_id> <epic_key> <feature_branch> <gh_issue_number>
# Reads CLAUDE_ROUTINE_FIRE_URL_<UPPER_REPO> and CLAUDE_ROUTINE_TOKEN_<UPPER_REPO> from environment.
# Hyphens in repo names are converted to underscores in the env var suffix (e.g. gcp-setup → GCP_SETUP).
# On success: prints the claude_code_session_url from the response body to stdout and exits 0.
# On failure: prints a descriptive error to stderr and exits 1.

set -euo pipefail

repo="${1:?Usage: claude-trigger.sh <repo> <beads_task_id|-> <epic_key> <feature_branch> <gh_issue_number>}"
beads_task_id="${2:?Usage: claude-trigger.sh <repo> <beads_task_id|-> <epic_key> <feature_branch> <gh_issue_number>}"
epic_key="${3:?Usage: claude-trigger.sh <repo> <beads_task_id|-> <epic_key> <feature_branch> <gh_issue_number>}"
feature_branch="${4:?Usage: claude-trigger.sh <repo> <beads_task_id|-> <epic_key> <feature_branch> <gh_issue_number>}"
gh_issue_number="${5:?Usage: claude-trigger.sh <repo> <beads_task_id|-> <epic_key> <feature_branch> <gh_issue_number>}"
# beads_task_id may be '-' (placeholder) for GH-only epics with no beads task; pass as empty in payload.
[[ "$beads_task_id" == "-" ]] && beads_task_id=""

# Convert repo name to env var suffix: hyphens → underscores, lowercase → uppercase
repo_upper=$(echo "${repo//-/_}" | tr '[:lower:]' '[:upper:]')

fire_url_var="CLAUDE_ROUTINE_FIRE_URL_${repo_upper}"
token_var="CLAUDE_ROUTINE_TOKEN_${repo_upper}"

fire_url="${!fire_url_var:-}"
token="${!token_var:-}"

if [ -z "$fire_url" ]; then
    echo "ERROR: ${fire_url_var} is not set" >&2
    exit 1
fi

if [ -z "$token" ]; then
    echo "ERROR: ${token_var} is not set" >&2
    exit 1
fi

payload=$(printf '{"text": "BEADS_TASK_ID=%s EPIC_KEY=%s REPO=%s FEATURE_BRANCH=%s GH_ISSUE_NUMBER=%s"}' \
    "$beads_task_id" "$epic_key" "$repo" "$feature_branch" "$gh_issue_number")

tmp_body=$(mktemp)
trap 'rm -f "$tmp_body"' EXIT

http_code=$(curl -s -o "$tmp_body" -w "%{http_code}" -X POST \
    -H "Authorization: Bearer ${token}" \
    -H "Content-Type: application/json" \
    -H "anthropic-version: 2023-06-01" \
    -H "anthropic-beta: experimental-cc-routine-2026-04-01" \
    --data "$payload" \
    "$fire_url") || {
    echo "ERROR: curl failed when triggering cloud routine for repo '${repo}' task '${beads_task_id}'" >&2
    exit 1
}

if [ "${http_code}" != "200" ]; then
    echo "ERROR: Cloud routine trigger returned HTTP ${http_code} (expected 200) for repo '${repo}' task '${beads_task_id}'" >&2
    exit 1
fi

session_url=$(python3 -c "
import json, sys
try:
    body = json.load(open(sys.argv[1]))
except Exception as e:
    print(f'Failed to parse response JSON: {e}', file=sys.stderr)
    sys.exit(1)
url = body.get('claude_code_session_url', '')
if not url:
    print('claude_code_session_url missing or empty in response', file=sys.stderr)
    sys.exit(1)
print(url)
" "$tmp_body") || {
    echo "ERROR: Could not extract claude_code_session_url from response body" >&2
    exit 1
}

echo "$session_url"
