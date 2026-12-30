#!/usr/bin/env bash
# Manage the Implementation Stages checklist in a GH issue body.
# Usage: gh-checklist.sh <action> <repo> <issue-number> [args]
# Actions:
#   create <spec-file>  — append checklist from ## Stage N: headings; idempotent (skips if the
#                         "## Implementation Stages" heading exists)
#   tick <N>            — mark stage N (1-based) as [x] via PATCH
#   get <N>             — exits 0 if stage N is checked, 1 if unchecked, 2 if N out of range,
#                         3 if GitHub could not be read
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

# Only lines below the last "## Implementation Stages" heading are checklist items, so a similar
# line in the original issue text is never mistaken for one.
# Prelude for the snippets below: defines lines, and items as (index into lines, is checked).
PARSE_PY="
import sys
lines = sys.stdin.read().splitlines(keepends=True)
start = max((i for i, l in enumerate(lines) if l.strip() == '## Implementation Stages'), default=len(lines))
items = [(i, l.startswith('- [x]')) for i, l in enumerate(lines)
         if i > start and l.startswith(('- [ ] Stage ', '- [x] Stage '))]
"

case "$ACTION" in
    create)
        SPEC_FILE="${4:?Usage: gh-checklist.sh create <repo> <issue-number> <spec-file>}"
        BODY=$(_fetch_body)
        # Idempotent. A bare --- is not enough: issue bodies often have one, e.g. above a footer.
        if grep -qxF '## Implementation Stages' <<< "${BODY//$'\r'/}"; then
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
        # Via a file, so that a failure here stops the script before the body is overwritten.
        UPDATED=$(mktemp)
        trap 'rm -f "$UPDATED"' EXIT
        printf '%s\n' "$BODY" | python3 -c "${PARSE_PY}
n = int(sys.argv[1])
if not 1 <= n <= len(items):
    sys.exit(f'ERROR: no stage {n} in the checklist')
i = items[n - 1][0]
lines[i] = lines[i].replace('- [ ]', '- [x]', 1)
sys.stdout.write(''.join(lines))
" "$N" > "$UPDATED"
        _patch_body < "$UPDATED"
        ;;
    get)
        N="${4:?Usage: gh-checklist.sh get <repo> <issue-number> <N>}"
        # gh-verify-trusted-edit.sh exits 2 if GitHub could not be read, which here means out of range.
        VERIFY_STATUS=0
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER" || VERIFY_STATUS=$?
        [ "$VERIFY_STATUS" -ne 2 ] || exit 3
        [ "$VERIFY_STATUS" -eq 0 ] || exit "$VERIFY_STATUS"
        BODY=$(_fetch_body) || exit 3
        printf '%s\n' "$BODY" | python3 -c "${PARSE_PY}
n = int(sys.argv[1])
if not 1 <= n <= len(items):
    sys.exit(2)
sys.exit(0 if items[n - 1][1] else 1)
" "$N"
        ;;
    count)
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "${PARSE_PY}
print(len(items))
"
        ;;
    first-unchecked)
        "${SCRIPT_DIR}/gh-verify-trusted-edit.sh" "$REPO" "$ISSUE_NUMBER"
        BODY=$(_fetch_body)
        printf '%s\n' "$BODY" | python3 -c "${PARSE_PY}
# Prints nothing if all are done. An epic with no checklist is an error, not a finished epic.
if not items:
    sys.exit('ERROR: no Implementation Stages checklist found')
print(next((n for n, (_, done) in enumerate(items, 1) if not done), ''))
"
        ;;
    *)
        echo "Unknown action '${ACTION}'. Expected: create, tick, get, count, first-unchecked" >&2
        exit 2
        ;;
esac
