#!/usr/bin/env bash
# Publish a completed stage: one commit on the epic's feature branch, and one PR for the epic.
# Run by the Jenkins job, not by the worker agent, from the target repo checkout after claude exits.
#
# 1. Verify the worker succeeded: no errors in its run log, bead still in_progress, and commits made
# 2. Fold the stage's commits into one, tagged with a "Beads-Task: <id>" trailer
# 3. Push the feature branch and open the epic's draft PR if there isn't one
# 4. Claim the next stage (if given), then close this one. In that order so a concurrent Majordomo
#    run never sees the next stage as ready and launches a second worker.
#
# Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [next_beads_task_id]
# Requires: BEADS_TASK_ID, FEATURE_BRANCH, BASE_BRANCH, EPIC_KEY, REPO, GH_ISSUE_NUMBER env vars
# Output (stdout): a single-line JSON run log, readable by notify-pr-discord.js and check-run-errors.py
# On failure exits 1; unpushed work is saved by push-partial-work.sh and the bead is left as the
# worker left it. A bead still in_progress is recovered by the sweep job.

set -euo pipefail

STAGE_BASE_SHA="${1:?Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [next_beads_task_id]}"
REPORT_FILE="${2:?Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [next_beads_task_id]}"
NEXT_TASK_ID="${3:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

emit() {
    # emit <status> <message> [pr_url]
    python3 -c "
import json, os, sys
status, message, pr_url = sys.argv[1:4]
ok = status == 'success'
step = {'step': 'publish_stage', 'status': 'ok' if ok else 'error', 'message': message}
if pr_url:
    step['pr_url'] = pr_url
print(json.dumps({'beads_task_id': os.environ['BEADS_TASK_ID'], 'status': status,
                  'steps': [step], 'errors': [] if ok else [message]}))
" "$1" "$2" "${3:-}"
}

fail() {
    echo "publish-stage: $1" >&2
    "${SCRIPT_DIR}/push-partial-work.sh" "$1" >&2 \
        || echo "publish-stage: could not save partial work" >&2
    emit failure "$1"
    exit 1
}

# --- 1. Verify ---------------------------------------------------------------
python3 "${SCRIPT_DIR}/check-run-errors.py" "$REPORT_FILE" \
    || fail "worker reported a failure for ${BEADS_TASK_ID}; stage not published"

_BD_TASK_JSON=$(bd show "$BEADS_TASK_ID" --json) \
    || fail "could not read bead ${BEADS_TASK_ID}; stage not published"
STATUS=$(echo "$_BD_TASK_JSON" \
    | python3 -c "import json,sys; print(json.load(sys.stdin)[0].get('status') or '')") \
    || fail "could not read bead ${BEADS_TASK_ID}; stage not published"
[ "$STATUS" = "in_progress" ] \
    || fail "bead ${BEADS_TASK_ID} is '${STATUS}', not in_progress; stage not published"
# Derive STAGE_NUM from the bead title and export it so push-partial-work.sh picks it up.
export STAGE_NUM
STAGE_NUM=$(echo "$_BD_TASK_JSON" | python3 -c "
import json, sys, re
t = json.load(sys.stdin)
title = t[0].get('title', '')
m = re.search(r'Stage (\d+):', title)
print(m.group(1) if m else '')
" 2>/dev/null) || STAGE_NUM=""

BRANCH=$(git branch --show-current)
[ "$BRANCH" = "$FEATURE_BRANCH" ] \
    || fail "expected branch ${FEATURE_BRANCH} but found '${BRANCH}'; stage not published"

[ "$(git rev-list --count "${STAGE_BASE_SHA}..HEAD")" -gt 0 ] \
    || fail "worker made no commit for ${BEADS_TASK_ID}; stage not published"

git fetch -q origin "$FEATURE_BRANCH" \
    || fail "could not fetch ${FEATURE_BRANCH}; stage not published"

if git merge-base --is-ancestor HEAD "origin/${FEATURE_BRANCH}"; then
    # The commits are already public, so they can't be folded without a force push.
    echo "publish-stage: WARNING: ${BEADS_TASK_ID} was already pushed; leaving its commits as they are" >&2
else
    # --- 2. Fold -------------------------------------------------------------
    # Use Epic-Stage trailer when EPIC_KEY and STAGE_NUM are available; fall back to Beads-Task.
    if [[ -n "${EPIC_KEY:-}" && -n "${STAGE_NUM:-}" ]]; then
        _TRAILER="Epic-Stage: ${EPIC_KEY}/${STAGE_NUM}"
    else
        _TRAILER="Beads-Task: ${BEADS_TASK_ID}"
    fi
    MESSAGE=$(git log --reverse --no-merges --format=%B "${STAGE_BASE_SHA}..HEAD" \
        | git interpret-trailers --if-exists replace --trailer "$_TRAILER")
    ORIG_SHA=$(git rev-parse HEAD)
    # commit-tree leaves the index and working tree alone, so stray uncommitted files stay uncommitted.
    STAGE_COMMIT=$(git commit-tree "HEAD^{tree}" -p "$STAGE_BASE_SHA" <<< "$MESSAGE") \
        || fail "could not create the stage commit for ${BEADS_TASK_ID}"
    git update-ref HEAD "$STAGE_COMMIT" "$ORIG_SHA" \
        || fail "could not create the stage commit for ${BEADS_TASK_ID}"

    # --- 3. Push -------------------------------------------------------------
    # The draft PR is open while stages run, so a human may have pushed to the branch meanwhile.
    if ! git merge-base --is-ancestor "origin/${FEATURE_BRANCH}" HEAD; then
        if ! git rebase -q --autostash "origin/${FEATURE_BRANCH}" >&2; then
            git rebase --abort >&2 || true
            fail "stage commit for ${BEADS_TASK_ID} conflicts with new commits on ${FEATURE_BRANCH}"
        fi
    fi
    git push -q origin "HEAD:refs/heads/${FEATURE_BRANCH}" >&2 \
        || fail "could not push ${FEATURE_BRANCH}"
fi

# Not fatal: the next stage retries, and Majordomo Step 9 opens the PR if none exists by the end.
PR_URL=$("${SCRIPT_DIR}/ensure-epic-pr.sh" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER") || {
    echo "publish-stage: WARNING: could not open the draft PR for ${FEATURE_BRANCH}" >&2
    PR_URL=""
}

# --- 4. Advance beads --------------------------------------------------------
CLAIM_FAILED=""
if [ -n "$NEXT_TASK_ID" ]; then
    "${SCRIPT_DIR}/beads-write.sh" update "$NEXT_TASK_ID" --claim >&2 || CLAIM_FAILED=1
fi

"${SCRIPT_DIR}/beads-write.sh" close "$BEADS_TASK_ID" >&2 \
    || echo "publish-stage: WARNING: could not close ${BEADS_TASK_ID}; the sweep job will close it" >&2

if [ -n "$CLAIM_FAILED" ]; then
    MESSAGE="published ${BEADS_TASK_ID} but could not claim next stage ${NEXT_TASK_ID}"
    echo "publish-stage: ${MESSAGE}" >&2
    emit failure "$MESSAGE" "$PR_URL"
    exit 1
fi

emit success "published ${BEADS_TASK_ID} to ${FEATURE_BRANCH}" "$PR_URL"
