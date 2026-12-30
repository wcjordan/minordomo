#!/usr/bin/env bash
# Encapsulates the needs-input protocol:
# 1. Apply the needs-input label to a GitHub issue
# 2. Post a comment to that issue
# 3. Release the stage claim so the sweep can retry after 12 hours
# Usage: apply-needs-input.sh <repo> <issue_number> <comment_body>

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: apply-needs-input.sh <repo> <issue_number> <comment_body>" >&2
    exit 2
fi

repo="$1"
issue_number="$2"
comment_body="$3"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Look up gh-claim-stage.sh via PATH first (allows test mocking), fall back to SCRIPT_DIR.
GH_CLAIM_STAGE=$(command -v gh-claim-stage.sh 2>/dev/null || echo "${SCRIPT_DIR}/gh-claim-stage.sh")

gh issue edit "${issue_number}" --repo "wcjordan/${repo}" --add-label needs-input \
    || { echo "Failed to apply needs-input label to issue ${issue_number}" >&2; exit 1; }

gh issue comment "${issue_number}" --repo "wcjordan/${repo}" --body "${comment_body}" \
    || { echo "Failed to post comment to issue ${issue_number}" >&2; exit 1; }

# Release the stage claim so the sweep can retry after 12 hours.
"${GH_CLAIM_STAGE}" release "${repo}" "${issue_number}" || true

discord_send_script="${DISCORD_SEND_SCRIPT:-${SCRIPT_DIR}/discord-send.js}"
node "${discord_send_script}" "Human input requested: https://github.com/wcjordan/${repo}/issues/${issue_number}" || true
