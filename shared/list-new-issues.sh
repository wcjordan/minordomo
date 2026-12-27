#!/usr/bin/env bash
# List open GH issues in a repo that Majordomo has not ingested yet.
# Single source of truth for the Step 3 filters; also used by check-work-needed.py so the
# pre-launch check and Majordomo always agree on what counts as a new issue.
# Usage: shared/list-new-issues.sh <repo>
# Output (stdout): JSON object
#   {"repo", "total", "skipped_label": [numbers], "skipped_ingested": N, "skipped_author": N,
#    "issues": [{number, title, labels, url, author}]}
# Exits non-zero if the config or the issue list cannot be read.

set -euo pipefail

REPO="${1:?Usage: list-new-issues.sh <repo>}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="${SCRIPT_DIR}/config.yaml"

"${SCRIPT_DIR}/ensure-gh-labels.sh" "$REPO"

gh issue list --repo "wcjordan/${REPO}" --state open --limit 500 \
    --json number,title,author,labels,url \
| python3 -c "
import json, sys
import yaml

repo, config_path = sys.argv[1:3]
with open(config_path) as f:
    allowed = set(yaml.safe_load(f)['allowed_gh_users'])

issues = json.load(sys.stdin)
result = {'repo': repo, 'total': len(issues), 'skipped_label': [],
          'skipped_ingested': 0, 'skipped_author': 0, 'issues': []}
for issue in issues:
    labels = {l.get('name') for l in issue.get('labels', [])}
    if (issue.get('author') or {}).get('login') not in allowed:
        result['skipped_author'] += 1
    elif labels & {'backlog', 'skip'}:
        result['skipped_label'].append(issue['number'])
    elif labels & {'pipeline-ingested', 'beads-ingested'}:
        # beads-ingested: tracked in beads; migrate-beads-epics.py moves it to GitHub tracking.
        result['skipped_ingested'] += 1
    else:
        result['issues'].append(issue)
print(json.dumps(result))
" "$REPO" "$CONFIG"
