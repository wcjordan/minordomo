#!/usr/bin/env bash
# List a repo's open epics that carry a given pipeline label.
# Single source of truth for the prompt's queries and check-work-needed.py, so they always agree.
# Leaves out PRs, issues whose author is not in allowed_gh_users, and issues labelled backlog, skip
# or state:blocked-untrusted-edit.
# Usage: gh-list-epics.sh <repo> <label>
# Output (stdout): JSON array of {number, title, epic_key, priority, needs_input}, where priority is
# 0-4 (0 = P0, default 2), sorted by priority and then issue number.
# Exits non-zero if GitHub could not be read.

set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: gh-list-epics.sh <repo> <label>" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

gh api "/repos/wcjordan/$1/issues?labels=$2&state=open&per_page=100" --paginate --jq '.[]' \
| python3 -c "
import json, os, subprocess, sys
import yaml

script_dir, repo = sys.argv[1:]
with open(os.path.join(script_dir, 'config.yaml')) as f:
    allowed = set(yaml.safe_load(f)['allowed_gh_users'])

epics = []
text = sys.stdin.read().strip()
decoder = json.JSONDecoder()
while text:
    issue, end = decoder.raw_decode(text)
    text = text[end:].lstrip()
    labels = {l['name'] for l in issue.get('labels', [])}
    # REST names a GitHub App's account '<app>[bot]'; the config lists it without the suffix.
    author = ((issue.get('user') or {}).get('login') or '').removesuffix('[bot]')
    if 'pull_request' in issue or author not in allowed:
        continue
    if labels & {'backlog', 'skip', 'state:blocked-untrusted-edit'}:
        continue
    key = subprocess.run([os.path.join(script_dir, 'resolve-epic-key.sh'), repo, str(issue['number'])],
                         stdout=subprocess.PIPE, text=True, check=True).stdout.strip()
    epics.append({'number': issue['number'], 'title': issue['title'], 'epic_key': key,
                  'priority': next((n for n in range(5) if f'P{n}' in labels), 2),
                  'needs_input': 'needs-input' in labels})
print(json.dumps(sorted(epics, key=lambda e: (e['priority'], e['number']))))
" "$SCRIPT_DIR" "$1"
