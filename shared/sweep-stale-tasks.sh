#!/usr/bin/env bash
# Sweeps stale in-progress beads tasks back to open.
# A task is stale if started_at is more than 12 hours ago and it has no open PR.
# A Stage task whose commit is already on the feature branch is closed instead: its job died between
# pushing the stage and closing the bead.
# Usage: shared/sweep-stale-tasks.sh
# Exits 0 always (partial success is better than aborting the sweep).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# _run_gh_sweep — sweep stale stage-in-progress GH labels across all repos in config.yaml.
# Called at every exit point so the GH sweep always runs regardless of beads sweep outcome.
_run_gh_sweep() {
    local CONFIG_FILE="${SCRIPT_DIR}/config.yaml"
    local gh_swept_count=0 gh_ticked_count=0 gh_comment_errors=0

    local REPOS=""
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

    local repo=""
    while IFS= read -r repo; do
        [ -z "$repo" ] && continue

        local ISSUES_JSON=""
        ISSUES_JSON=$(gh api "repos/wcjordan/${repo}/issues?labels=stage-in-progress&state=open&per_page=100" \
            2>/dev/null) || ISSUES_JSON="[]"

        local ISSUE_NUMBERS=""
        ISSUE_NUMBERS=$(python3 -c "
import json, sys
issues = json.loads(sys.argv[1])
for issue in issues:
    print(issue['number'])
" "$ISSUES_JSON" 2>/dev/null) || ISSUE_NUMBERS=""

        local issue_number=""
        while IFS= read -r issue_number; do
            [ -z "$issue_number" ] && continue

            local TIMELINE_JSON=""
            TIMELINE_JSON=$(gh api \
                "repos/wcjordan/${repo}/issues/${issue_number}/timeline?per_page=100" \
                --paginate 2>/dev/null) || TIMELINE_JSON="[]"

            local LABEL_AGE_HOURS="-1"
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

            local is_stale="no"
            is_stale=$(python3 -c "
age = float('${LABEL_AGE_HOURS}')
print('yes' if age > 12 else 'no')
" 2>/dev/null) || is_stale="no"
            [ "$is_stale" = "yes" ] || continue

            local ISSUE_TITLE=""
            ISSUE_TITLE=$(python3 -c "
import json, sys
issues = json.loads(sys.argv[1])
for issue in issues:
    if str(issue['number']) == '${issue_number}':
        print(issue.get('title', ''))
        break
" "$ISSUES_JSON" 2>/dev/null) || ISSUE_TITLE=""

            local EPIC_KEY=""
            EPIC_KEY=$("${SCRIPT_DIR}/gh-epic-key.sh" "$repo" "$issue_number" "$ISSUE_TITLE" 2>/dev/null) || {
                echo "WARN: Could not derive epic key for GH issue ${repo}#${issue_number}, skipping" >&2
                continue
            }

            local open_pr_count=0
            open_pr_count=$(gh pr list \
                --repo "wcjordan/${repo}" \
                --head "feature/${EPIC_KEY}" \
                --state open \
                --json number 2>/dev/null \
                | python3 -c "import json,sys; print(len(json.load(sys.stdin)))" 2>/dev/null) || open_pr_count=0
            [ "${open_pr_count}" -gt 0 ] && continue

            local STAGE_NUM=""
            STAGE_NUM=$("${SCRIPT_DIR}/gh-checklist.sh" first-unchecked "$repo" "$issue_number" 2>/dev/null) || STAGE_NUM=""

            local already_published="no"
            if [ -n "$STAGE_NUM" ]; then
                local COMMIT_MESSAGES=""
                COMMIT_MESSAGES=$(gh api \
                    "repos/wcjordan/${repo}/commits?sha=feature/${EPIC_KEY}&per_page=100" \
                    --jq '.[].commit.message' 2>/dev/null) || COMMIT_MESSAGES=""
                if echo "$COMMIT_MESSAGES" | grep -qxF "Epic-Stage: ${EPIC_KEY}/${STAGE_NUM}"; then
                    already_published="yes"
                fi
            fi

            local utc_ts=""
            utc_ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

            if [ "$already_published" = "yes" ] && [ -n "$STAGE_NUM" ]; then
                if "${SCRIPT_DIR}/gh-checklist.sh" tick "$repo" "$issue_number" "$STAGE_NUM" 2>/dev/null; then
                    gh_ticked_count=$((gh_ticked_count + 1))
                else
                    echo "ERROR: Failed to tick checklist stage ${STAGE_NUM} for GH issue ${repo}#${issue_number}" >&2
                fi
            else
                local comment_body="Sweep job released the \`stage-in-progress\` claim on this issue at \`${utc_ts}\`. The stage had been claimed for more than 12 hours — likely due to a Jenkins container crash. Majordomo will re-queue it on the next run."
                gh issue comment "$issue_number" \
                    --repo "wcjordan/${repo}" \
                    --body "$comment_body" 2>/dev/null || {
                    echo "ERROR: Failed to post comment on GH issue ${repo}#${issue_number}" >&2
                    gh_comment_errors=$((gh_comment_errors + 1))
                }
                gh_swept_count=$((gh_swept_count + 1))
            fi

            "${SCRIPT_DIR}/gh-claim-stage.sh" release "$repo" "$issue_number" 2>/dev/null || true

        done <<< "$ISSUE_NUMBERS"
    done <<< "$REPOS"

    if [ "$gh_ticked_count" -gt 0 ]; then
        echo "Ticked ${gh_ticked_count} already-published GH stage(s) and released claim."
    fi
    if [ "$gh_swept_count" -gt 0 ] || [ "$gh_comment_errors" -gt 0 ]; then
        echo "GH sweep: released ${gh_swept_count} stale claim(s) (${gh_comment_errors} comment errors)."
    fi
}

# Step 1: List all in-progress tasks.
IN_PROGRESS_JSON=$(bd list --status=in_progress --json 2>/dev/null) || IN_PROGRESS_JSON="[]"

if [ -z "$IN_PROGRESS_JSON" ] || [ "$IN_PROGRESS_JSON" = "[]" ]; then
    _run_gh_sweep
    echo "Swept 0 stale task(s) to open (0 comment errors)."
    exit 0
fi

swept_count=0
closed_count=0
comment_errors=0

# Step 1b: Fast-reset Plan beads with the needs-input label (no 12-hour wait).
# Cloud sessions post questions and exit, leaving the bead in_progress; the sweep detects this
# via the needs-input label and immediately re-opens the bead so the question-answer cycle
# does not stall.
PLAN_FAST_RESET_IDS=""
PLAN_BEAD_IDS=$(echo "$IN_PROGRESS_JSON" | python3 -c "
import json, sys
tasks = json.load(sys.stdin)
for task in tasks:
    if task.get('title', '').startswith('Plan:'):
        print(task['id'])
") || PLAN_BEAD_IDS=""

while IFS= read -r task_id; do
    [ -z "$task_id" ] && continue

    story_output=$("${SCRIPT_DIR}/get-story-key.sh" "$task_id" 2>/dev/null) || {
        echo "WARN: Could not derive story info for plan task ${task_id}, skipping fast-reset check" >&2
        continue
    }
    gh_issue_number=$(echo "$story_output" | sed -n '2p')
    repo=$(echo "$story_output" | sed -n '3p')

    has_needs_input=$(gh issue view "$gh_issue_number" --repo "wcjordan/${repo}" --json labels 2>/dev/null \
        | python3 -c "import json,sys; labels=json.load(sys.stdin).get('labels',[]); print('yes' if any(l.get('name')=='needs-input' for l in labels) else 'no')" 2>/dev/null) || has_needs_input="no"

    [ "$has_needs_input" = "yes" ] || continue

    PLAN_FAST_RESET_IDS="${PLAN_FAST_RESET_IDS} ${task_id}"

    utc_ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    comment_body="Sweep job reset this task to \`open\` at \`${utc_ts}\`. The cloud planning session posted questions and exited — the task will restart after a human answers on the issue."

    gh issue comment "$gh_issue_number" \
        --repo "wcjordan/${repo}" \
        --body "$comment_body" 2>/dev/null || {
        echo "ERROR: Failed to post comment on GH issue ${gh_issue_number} for task ${task_id}" >&2
        comment_errors=$((comment_errors + 1))
    }

    if "${SCRIPT_DIR}/beads-write.sh" update "$task_id" --status open 2>/dev/null; then
        swept_count=$((swept_count + 1))
    else
        echo "ERROR: Failed to reset task ${task_id} to open" >&2
    fi

done <<< "$PLAN_BEAD_IDS"

# Exclude fast-reset plan tasks from the stale check to avoid double-processing.
IN_PROGRESS_JSON=$(echo "$IN_PROGRESS_JSON" | python3 -c "
import json, sys
fast_reset = set(sys.argv[1].split()) if sys.argv[1].strip() else set()
tasks = json.load(sys.stdin)
print(json.dumps([t for t in tasks if t['id'] not in fast_reset]))
" "$PLAN_FAST_RESET_IDS") || IN_PROGRESS_JSON="[]"

if [ -z "$IN_PROGRESS_JSON" ] || [ "$IN_PROGRESS_JSON" = "[]" ]; then
    if [ "$closed_count" -gt 0 ]; then
        echo "Closed ${closed_count} already-published stage task(s)."
    fi
    _run_gh_sweep
    echo "Swept ${swept_count} stale task(s) to open (${comment_errors} comment errors)."
    exit 0
fi

# Step 2: Filter to tasks started more than 12 hours ago.
STALE_JSON=$(echo "$IN_PROGRESS_JSON" | python3 -c "
import json, sys
from datetime import datetime, timezone

tasks = json.load(sys.stdin)
now = datetime.now(timezone.utc)
stale = []
for task in tasks:
    started_at = task.get('started_at')
    if not started_at:
        continue
    try:
        started_dt = datetime.fromisoformat(started_at.replace('Z', '+00:00'))
        age_hours = (now - started_dt).total_seconds() / 3600
        if age_hours > 12:
            stale.append(task)
    except (ValueError, AttributeError):
        pass
print(json.dumps(stale))
") || STALE_JSON="[]"

TASK_IDS=$(echo "$STALE_JSON" | python3 -c "
import json, sys
tasks = json.load(sys.stdin)
for task in tasks:
    print(task['id'])
") || TASK_IDS=""

while IFS= read -r task_id; do
    [ -z "$task_id" ] && continue

    # Step 3: Derive story info (epic key, GH issue number, repo) via get-story-key.sh.
    story_output=$("${SCRIPT_DIR}/get-story-key.sh" "$task_id" 2>/dev/null) || {
        echo "ERROR: Could not derive story info for task ${task_id}" >&2
        comment_errors=$((comment_errors + 1))
        if "${SCRIPT_DIR}/beads-write.sh" update "$task_id" --status open 2>/dev/null; then
            swept_count=$((swept_count + 1))
        else
            echo "ERROR: Failed to reset task ${task_id} to open" >&2
        fi
        continue
    }
    epic_key=$(echo "$story_output" | sed -n '1p')
    gh_issue_number=$(echo "$story_output" | sed -n '2p')
    repo=$(echo "$story_output" | sed -n '3p')

    # Step 4: Skip tasks that have an open PR — they are in review, not orphaned.
    open_pr_count=$(gh pr list \
        --repo "wcjordan/${repo}" \
        --head "task/${task_id}" \
        --state open \
        --json number 2>/dev/null \
        | python3 -c "import json,sys; print(len(json.load(sys.stdin)))" 2>/dev/null) || open_pr_count=0

    if [ "${open_pr_count}" -gt 0 ]; then
        continue
    fi

    # Step 4b: Skip tasks that have a merged PR — PR was merged on a weekend
    # while Majordomo was not running; it will close the task on Monday.
    if "${SCRIPT_DIR}/check-pr-merged.sh" "$repo" "$epic_key" "$task_id" >/dev/null 2>&1; then
        echo "Skipping task ${task_id}: merged PR found, Majordomo will close it."
        continue
    fi

    # Step 4c: Close Stage tasks that were already published. If GitHub can't be read, leave the
    # task for the next sweep rather than risk implementing the stage twice.
    pushed_exit=0
    "${SCRIPT_DIR}/check-stage-pushed.sh" "$repo" "$epic_key" "$task_id" || pushed_exit=$?
    if [ "$pushed_exit" -eq 0 ]; then
        if "${SCRIPT_DIR}/beads-write.sh" close "$task_id" 2>/dev/null; then
            closed_count=$((closed_count + 1))
        else
            echo "ERROR: Failed to close task ${task_id}" >&2
        fi
        continue
    elif [ "$pushed_exit" -ne 1 ]; then
        echo "ERROR: Could not check the feature branch for task ${task_id}; skipping" >&2
        continue
    fi

    # Step 5a: Post comment on GH issue before resetting; failure does not block reset.
    utc_ts=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    comment_body="Sweep job reset this task to \`open\` at \`${utc_ts}\`. It had been \`in_progress\` for more than 12 hours — likely due to a Jenkins container crash. Majordomo will re-queue it on the next run."

    gh issue comment "$gh_issue_number" \
        --repo "wcjordan/${repo}" \
        --body "$comment_body" 2>/dev/null || {
        echo "ERROR: Failed to post comment on GH issue ${gh_issue_number} for task ${task_id}" >&2
        comment_errors=$((comment_errors + 1))
    }

    # Step 5b: Reset task to open.
    if "${SCRIPT_DIR}/beads-write.sh" update "$task_id" --status open 2>/dev/null; then
        swept_count=$((swept_count + 1))
    else
        echo "ERROR: Failed to reset task ${task_id} to open" >&2
    fi

done <<< "$TASK_IDS"

if [ "$closed_count" -gt 0 ]; then
    echo "Closed ${closed_count} already-published stage task(s)."
fi
_run_gh_sweep
echo "Swept ${swept_count} stale task(s) to open (${comment_errors} comment errors)."
exit 0
