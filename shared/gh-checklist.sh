#!/usr/bin/env bash
# Manage the Implementation Stages checklist in a GH issue body.
# Usage: gh-checklist.sh <action> <repo> <issue-number> [args]
# Actions:
#   create <spec-file>  — append checklist from ## Stage N: headings; idempotent (skips if --- separator exists)
#   tick <N>            — mark stage N (1-based) as [x] via PATCH
#   get <N>             — exits 0 if stage N is checked, 1 if unchecked, 2 if N out of range
#   count               — print total number of checklist items
#   first-unchecked     — print number of first unchecked stage, or nothing if all done
# All read/write actions except create go through gh-verify-trusted-edit.sh (trust gate).

set -euo pipefail

if [ "$#" -lt 3 ]; then
    echo "Usage: gh-checklist.sh <action> <repo> <issue-number> [args]" >&2
    exit 2
fi

ACTION="$1"
REPO="$2"
ISSUE_NUMBER="$3"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

_fetch_body() {
    gh api "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}" \
        | python3 -c "import json, sys; print(json.load(sys.stdin).get('body') or '')"
}

_patch_body() {
    # Reads updated body from stdin, encodes as JSON, and PATCHes the issue
    local tmp_json
    tmp_json=$(mktemp)
    python3 -c "
import json, sys
body = sys.stdin.read()
sys.stdout.write(json.dumps({'body': body}))
" > "$tmp_json"
    gh api --method PATCH "/repos/wcjordan/${REPO}/issues/${ISSUE_NUMBER}" --input "$tmp_json" > /dev/null
    rm -f "$tmp_json"
}

case "$ACTION" in
    create)
        SPEC_FILE="${4:?Usage: gh-checklist.sh create <repo> <issue-number> <spec-file>}"
        BODY=$(_fetch_body)
        # Idempotent: do nothing if the --- separator already exists
        if echo "$BODY" | grep -qE '^---$'; then
            exit 0
        fi
        # Parse ## Stage N: headings from spec file
        CHECKLIST=$(grep -E '^## Stage [0-9]+:' "$SPEC_FILE" | sed 's/^## /- [ ] /')
        if [ -z "$CHECKLIST" ]; then
            echo "ERROR: No '## Stage N:' headings found in ${SPEC_FILE}" >&2
            exit 1
        fi
        printf '%s\n\n---\n## Implementation Stages\n\n%s\n' "$BODY" "$CHECKLIST" | _patch_body
        ;;
    tick)
        N="${4:?Usage: gh-checklist.sh tick <repo> <issue-number> <N>}"
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "
import sys
n = int(sys.argv[1])
lines = sys.stdin.read().splitlines(keepends=True)
count = 0
for i, line in enumerate(lines):
    if line.startswith('- [ ] Stage ') or line.startswith('- [x] Stage '):
        count += 1
        if count == n:
            lines[i] = line.replace('- [ ] Stage ', '- [x] Stage ', 1)
            break
sys.stdout.write(''.join(lines))
" "$N" | _patch_body
        ;;
    get)
        N="${4:?Usage: gh-checklist.sh get <repo> <issue-number> <N>}"
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "
import sys
n = int(sys.argv[1])
lines = sys.stdin.read().splitlines()
items = [l for l in lines if l.startswith('- [ ] Stage ') or l.startswith('- [x] Stage ')]
if n < 1 or n > len(items):
    sys.exit(2)
sys.exit(0 if items[n-1].startswith('- [x]') else 1)
" "$N"
        ;;
    count)
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "
import sys
lines = sys.stdin.read().splitlines()
items = [l for l in lines if l.startswith('- [ ] Stage ') or l.startswith('- [x] Stage ')]
print(len(items))
"
        ;;
    first-unchecked)
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "
import sys
lines = sys.stdin.read().splitlines()
items = [l for l in lines if l.startswith('- [ ] Stage ') or l.startswith('- [x] Stage ')]
for i, item in enumerate(items, 1):
    if item.startswith('- [ ]'):
        print(i)
        sys.exit(0)
# all done, print nothing
"
        ;;
    *)
        echo "Unknown action '${ACTION}'. Expected: create, tick, get, count, first-unchecked" >&2
        exit 2
        ;;
esac
