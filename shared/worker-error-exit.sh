#!/usr/bin/env bash
# Encapsulates the error exit sequence for worker agents (non-needs-input path):
# 1. Apply the needs-input label to the GH issue (best-effort)
# 2. Post GH comment (best-effort)
# 3. Release the stage claim (best-effort; lets the sweep retry after 12h)
# Usage: worker-error-exit.sh <repo> <issue_number> <comment_body>

set -euo pipefail

if [ "$#" -ne 3 ]; then
    echo "Usage: worker-error-exit.sh <repo> <issue_number> <comment_body>" >&2
    exit 2
fi

repo="$1"
issue_number="$2"
comment_body="$3"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Look up gh-claim-stage.sh via PATH first (allows test mocking), fall back to SCRIPT_DIR.
GH_CLAIM_STAGE=$(command -v gh-claim-stage.sh 2>/dev/null || echo "${SCRIPT_DIR}/gh-claim-stage.sh")

# Step 1: Apply needs-input label (best-effort)
gh issue edit "${issue_number}" --repo "wcjordan/${repo}" --add-label needs-input \
    || echo "ERROR: Failed to apply needs-input label to issue ${issue_number}" >&2

# Step 2: Post GH comment (best-effort)
gh issue comment "${issue_number}" --repo "wcjordan/${repo}" --body "${comment_body}" \
    || echo "ERROR: Failed to post comment to issue ${issue_number}" >&2

# Step 3: Release stage claim (best-effort; sweep will retry after 12h if this fails)
"${GH_CLAIM_STAGE}" release "${repo}" "${issue_number}" \
    || echo "ERROR: Failed to release stage claim for issue ${issue_number}" >&2
