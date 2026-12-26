#!/usr/bin/env bash
# Sweeps stale in-progress beads tasks back to open.
# A task is stale if started_at is more than 12 hours ago and it has no open PR.
# A Stage task whose commit is already on the feature branch is closed instead: its job died between
# pushing the stage and closing the bead.
# Usage: shared/sweep-stale-tasks.sh
# Exits 0 always (partial success is better than aborting the sweep).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Step 1: List all in-progress tasks.
IN_PROGRESS_JSON=$(bd list --status=in_progress --json 2>/dev/null) || IN_PROGRESS_JSON="[]"

if [ -z "$IN_PROGRESS_JSON" ] || [ "$IN_PROGRESS_JSON" = "[]" ]; then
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
echo "Swept ${swept_count} stale task(s) to open (${comment_errors} comment errors)."
exit 0
