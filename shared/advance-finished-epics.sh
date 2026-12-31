#!/usr/bin/env bash
# Move epics whose stages are all ticked from state:implementing to state:awaiting-final-review.
# publish-stage.sh normally does this after the last stage. Majordomo ignores a finished epic that is
# still state:implementing, so without this one stays stuck if the worker job died before changing
# the labels, or the change failed.
# Leaves out epics with a stage-in-progress claim (a job may still be publishing) or needs-input.
# Run from majordomo/Jenkinsfile before check-work-needed.py.
# Usage: advance-finished-epics.sh
# Exits 1 if any epic could not be checked; the others are still processed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAILED=0

# Print "<number> <needs_input>" for each open epic in a repo with a label.
list_epics() {
    "${SCRIPT_DIR}/gh-list-epics.sh" "$1" "$2" | python3 -c "
import json, sys
for e in json.load(sys.stdin):
    print(e['number'], e['needs_input'])"
}

check_epic() {
    local repo="$1" number="$2" next_stage

    next_stage=$("${SCRIPT_DIR}/gh-checklist.sh" first-unchecked "$repo" "$number") || return 1
    [ -z "$next_stage" ] || return 0

    # Add the new label first, so a failure in between never leaves the issue without a state.
    "${SCRIPT_DIR}/gh-state-label.sh" set "$repo" "$number" state:awaiting-final-review || return 1
    "${SCRIPT_DIR}/gh-state-label.sh" remove "$repo" "$number" state:implementing || return 1
    if [ "${MAJORDOMO_DRY_RUN:-}" = "1" ]; then
        echo "Would move ${repo}#${number} to final review (all stages were already done)"
    else
        echo "Moved ${repo}#${number} to final review (all stages were already done)"
    fi
}

REPOS=$(python3 -c "
import sys, yaml
with open(sys.argv[1]) as f:
    print('\n'.join(p['repo'] for p in yaml.safe_load(f)['projects']))
" "${SCRIPT_DIR}/config.yaml")

for repo in $REPOS; do
    # List claims after epics: publish-stage.sh changes the labels before it releases its claim, so an
    # epic with no claim by then is not in the middle of being published. The claims are listed rather
    # than checked with gh-claim-stage.sh, which can't tell "no claim" from a failed read.
    if ! EPICS=$(list_epics "$repo" state:implementing) || ! CLAIMED=$(list_epics "$repo" stage-in-progress); then
        echo "ERROR: could not list implementing epics in ${repo}" >&2
        FAILED=1
        continue
    fi
    while read -r number needs_input; do
        if [ "$needs_input" != "False" ] || grep -q "^${number} " <<< "$CLAIMED"; then
            continue
        fi
        # stdin is the list of issues, so keep the commands inside from reading it.
        check_epic "$repo" "$number" < /dev/null || {
            echo "ERROR: could not check whether ${repo}#${number} is finished" >&2
            FAILED=1
        }
    done <<< "$EPICS"
done

exit "$FAILED"
