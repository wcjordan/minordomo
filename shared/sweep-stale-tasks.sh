#!/usr/bin/env bash
# Sweeps stale stage-in-progress GH labels across all repos in config.yaml.
# A stage claim is stale if it was applied more than 12 hours ago.
# A stage whose commit is already on the feature branch is ticked instead of released.
# Exits 0 always (partial success is better than aborting the sweep).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

CONFIG_FILE="${SCRIPT_DIR}/config.yaml"
gh_swept_count=0 gh_ticked_count=0 gh_comment_errors=0

REPOS=""
REPOS=$(python3 -c "
import sys
try:
    import yaml
except ImportError:
    sys.exit(0)
with open('${CONFIG_FILE}') as f:
    cfg = yaml.safe_load(f)
for p in cfg.get('projects', []):
    print(p['repo'])
" 2>/dev/null) || REPOS=""

repo=""
while IFS= read -r repo; do
    [ -z "$repo" ] && continue

    ISSUES_JSON=""
    ISSUES_JSON=$(gh api "repos/wcjordan/${repo}/issues?labels=stage-in-progress&state=open&per_page=100" \
        2>/dev/null) || ISSUES_JSON="[]"

    ISSUE_NUMBERS=""
    ISSUE_NUMBERS=$(python3 -c "
import json, sys
issues = json.loads(sys.argv[1])
for issue in issues:
    print(issue['number'])
" "$ISSUES_JSON" 2>/dev/null) || ISSUE_NUMBERS=""

    issue_number=""
    while IFS= read -r issue_number; do
        [ -z "$issue_number" ] && continue

        TIMELINE_JSON=""
        TIMELINE_JSON=$(gh api \
            "repos/wcjordan/${repo}/issues/${issue_number}/timeline?per_page=100" \
            --paginate 2>/dev/null) || TIMELINE_JSON="[]"

        LABEL_AGE_HOURS="-1"
        LABEL_AGE_HOURS=$(python3 -c "
import json, sys
from datetime import datetime, timezone
events = json.loads(sys.argv[1])
latest_dt = None
for ev in events:
    if ev.get('event') != 'labeled':
        continue
    lbl = ev.get('label', {})
    if lbl.get('name') != 'stage-in-progress':
        continue
    created_at = ev.get('created_at', '')
    try:
        dt = datetime.fromisoformat(created_at.replace('Z', '+00:00'))
        if latest_dt is None or dt > latest_dt:
            latest_dt = dt
    except (ValueError, AttributeError):
        pass
if latest_dt is None:
    print(-1)
else:
    now = datetime.now(timezone.utc)
    print((now - latest_dt).total_seconds() / 3600)
" "$TIMELINE_JSON" 2>/dev/null) || LABEL_AGE_HOURS="-1"

        is_stale="no"
        is_stale=$(python3 -c "
age = float('${LABEL_AGE_HOURS}')
print('yes' if age > 12 else 'no')
" 2>/dev/null) || is_stale="no"
        [ "$is_stale" = "yes" ] || continue

        # Cloud session claims are handled by Majordomo — leave them alone
        owns_exit=0
        "${SCRIPT_DIR}/worker_session.py" owns-claim "$repo" "$issue_number" 2>/dev/null || owns_exit=$?
        if [ "$owns_exit" -eq 0 ]; then
            continue
        elif [ "$owns_exit" -eq 2 ]; then
            echo "ERROR: Could not determine claim owner for ${repo}#${issue_number}; leaving claim for next sweep" >&2
            continue
        fi
        # owns_exit=1: Jenkins claim, proceed with sweep

        EPIC_KEY=""
        EPIC_KEY=$("${SCRIPT_DIR}/resolve-epic-key.sh" "$repo" "$issue_number" 2>/dev/null) || {
            echo "WARN: Could not derive epic key for GH issue ${repo}#${issue_number}, skipping" >&2
            continue
        }

        # An open feature PR says nothing about this claim: the epic's draft PR stays open from
        # the first stage to the last.
        STAGE_NUM=""
        next_step="Majordomo will re-queue it on the next run."
        if STAGE_NUM=$("${SCRIPT_DIR}/gh-checklist.sh" first-unchecked "$repo" "$issue_number" 2>/dev/null); then
            # Nothing unchecked: advance-finished-epics.sh moves the epic on once the claim is released.
            [ -n "$STAGE_NUM" ] || next_step="All stages are done, so Majordomo will move it to final review on the next run."
        else
            STAGE_NUM=""
        fi

        utc_ts=""
        utc_ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

        if [ -n "$STAGE_NUM" ]; then
            pushed_exit=0
            "${SCRIPT_DIR}/check-stage-pushed.sh" "$repo" "$EPIC_KEY" "$STAGE_NUM" || pushed_exit=$?
            if [ "$pushed_exit" -eq 0 ]; then
                if "${SCRIPT_DIR}/gh-checklist.sh" tick "$repo" "$issue_number" "$STAGE_NUM" 2>/dev/null; then
                    gh_ticked_count=$((gh_ticked_count + 1))
                else
                    echo "ERROR: Failed to tick checklist stage ${STAGE_NUM} for GH issue ${repo}#${issue_number}" >&2
                fi
                "${SCRIPT_DIR}/gh-claim-stage.sh" release "$repo" "$issue_number" 2>/dev/null || true
                continue
            elif [ "$pushed_exit" -eq 2 ]; then
                echo "ERROR: Could not read commits for GH issue ${repo}#${issue_number}; leaving claim for next sweep" >&2
                continue
            fi
            # pushed_exit=1: stage not yet published, fall through to release
        fi

        local_comment_body="Sweep job released the \`stage-in-progress\` claim on this issue at \`${utc_ts}\`. The stage had been claimed for more than 12 hours — likely because the worker failed or its job stopped. ${next_step}"
        gh issue comment "$issue_number" \
            --repo "wcjordan/${repo}" \
            --body "$local_comment_body" 2>/dev/null || {
            echo "ERROR: Failed to post comment on GH issue ${repo}#${issue_number}" >&2
            gh_comment_errors=$((gh_comment_errors + 1))
        }
        gh_swept_count=$((gh_swept_count + 1))

        "${SCRIPT_DIR}/gh-claim-stage.sh" release "$repo" "$issue_number" 2>/dev/null || true

    done <<< "$ISSUE_NUMBERS"
done <<< "$REPOS"

if [ "$gh_ticked_count" -gt 0 ]; then
    echo "Ticked ${gh_ticked_count} already-published GH stage(s) and released claim."
fi
echo "GH sweep: released ${gh_swept_count} stale claim(s) (${gh_comment_errors} comment errors)."
exit 0
