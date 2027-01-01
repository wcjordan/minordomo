#!/usr/bin/env bash
# Publish a completed stage: one commit on the epic's feature branch, and one PR for the epic.
# Run by the Jenkins job, not by the worker agent, from the target repo checkout after claude exits.
#
# 1. Verify the worker succeeded: no errors in its run log and the stage is not yet ticked
# 2. Fold the stage's commits into one, tagged with an "Epic-Stage: <key>/<N>" trailer
# 3. Push the feature branch and open the epic's draft PR if there isn't one
# 4. Tick the checklist for this stage. When all stages are done, transition to awaiting-final-review.
# 5. Release the stage claim only after the last stage is published.
#
# Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [--more-stages]
# Requires: EPIC_KEY, STAGE_NUM, FEATURE_BRANCH, BASE_BRANCH, REPO, GH_ISSUE_NUMBER env vars
# Output (stdout): a single-line JSON run log, readable by notify-pr-discord.js and check-run-errors.py
# On failure exits 1; unpushed work is saved by push-partial-work.sh. The claim is kept on failure
# so the stage is not relaunched every 30 minutes; the sweep releases it after 12 hours.

set -euo pipefail

STAGE_BASE_SHA="${1:?Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [--more-stages]}"
REPORT_FILE="${2:?Usage: publish-stage.sh <stage_base_sha> <worker_report_file> [--more-stages]}"
MORE_STAGES="${3:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

emit() {
    # emit <status> <err_step> <err_kind> <message> [retried_false] [pr_url]
    # For success, err_step and err_kind are ignored; pass "" for them.
    python3 -c "
import json, os, sys
status, err_step, err_kind, message = sys.argv[1:5]
retried = sys.argv[5] if len(sys.argv) > 5 else ''
pr_url  = sys.argv[6] if len(sys.argv) > 6 else ''
ok = status == 'success'
step_entry = {'step': 'publish_stage', 'status': 'ok' if ok else 'error', 'message': message}
if pr_url:
    step_entry['pr_url'] = pr_url
if ok:
    errors = []
else:
    next_map = {
        'checklist_read_failed': 'the sweep releases the claim after 12 hours',
        'stage_out_of_range':    'fix the checklist',
        'wrong_branch':          'the sweep releases the claim after 12 hours',
        'no_commit':             'the sweep releases the claim after 12 hours',
        'fetch_failed':          'the sweep releases the claim after 12 hours',
        'commit_failed':         'the sweep releases the claim after 12 hours',
        'rebase_conflict':       'resolve the conflict manually',
        'push_failed':           'the sweep releases the claim after 12 hours',
        'tick_failed':           'tick the checklist manually',
        'worker_failed':         'check the GitHub issue',
        'needs_input':           'check the GitHub issue for the question',
    }
    err = {'step': err_step, 'kind': err_kind, 'message': message,
           'next': next_map.get(err_kind, 'retried on the next run')}
    if retried == 'false':
        err['retried'] = False
    errors = [err]
print(json.dumps({'epic_key': os.environ.get('EPIC_KEY', ''), 'stage_num': os.environ.get('STAGE_NUM', ''),
                  'status': status, 'steps': [step_entry], 'errors': errors}))
" "$1" "$2" "$3" "$4" "${5:-}" "${6:-}"
}

fail() {
    # fail <kind> <message> [retried_false]
    local kind="$1" message="$2" retried="${3:-}"
    echo "publish-stage: $message" >&2
    "${SCRIPT_DIR}/push-partial-work.sh" "$message" >&2 \
        || echo "publish-stage: could not save partial work" >&2
    emit failure publish_stage "$kind" "$message" "$retried"
    exit 1
}

# --- 1. Verify ---------------------------------------------------------------
if ! python3 "${SCRIPT_DIR}/check-run-errors.py" "$REPORT_FILE"; then
    _WORKER_CLASS=$(python3 "${SCRIPT_DIR}/check-run-errors.py" --worker-failure "$REPORT_FILE" 2>/dev/null) \
        || _WORKER_CLASS='{}'
    _WORKER_STEP=$(python3 -c "import json,sys; print(json.loads(sys.argv[1]).get('step','worker_unknown'))" \
        "$_WORKER_CLASS" 2>/dev/null) || _WORKER_STEP=worker_unknown
    _WORKER_KIND=$(python3 -c "import json,sys; print(json.loads(sys.argv[1]).get('kind','worker_failed'))" \
        "$_WORKER_CLASS" 2>/dev/null) || _WORKER_KIND=worker_failed
    _WORKER_MSG="worker reported a failure for ${EPIC_KEY}/${STAGE_NUM}; stage not published"
    echo "publish-stage: $_WORKER_MSG" >&2
    "${SCRIPT_DIR}/push-partial-work.sh" "$_WORKER_MSG" >&2 \
        || echo "publish-stage: could not save partial work" >&2
    emit failure "$_WORKER_STEP" "$_WORKER_KIND" "$_WORKER_MSG"
    exit 1
fi

# Verify the stage is not already ticked (exit code from gh-checklist.sh get: 0=checked, 1=unchecked,
# 2=range error, 3=GitHub could not be read)
_CHECKLIST_STATUS=0
"${SCRIPT_DIR}/gh-checklist.sh" get "$REPO" "$GH_ISSUE_NUMBER" "$STAGE_NUM" && _CHECKLIST_STATUS=0 \
    || _CHECKLIST_STATUS=$?
if [ "$_CHECKLIST_STATUS" -eq 0 ]; then
    echo "publish-stage: WARNING: stage ${STAGE_NUM} of ${EPIC_KEY} is already ticked; leaving as-is" >&2
    emit success "" "" "stage ${STAGE_NUM} already published for ${EPIC_KEY}"
    exit 0
elif [ "$_CHECKLIST_STATUS" -eq 2 ]; then
    fail stage_out_of_range "stage ${STAGE_NUM} is out of range for ${EPIC_KEY} checklist" false
elif [ "$_CHECKLIST_STATUS" -ne 1 ]; then
    fail checklist_read_failed "could not read the ${EPIC_KEY} checklist from GitHub; stage ${STAGE_NUM} not published"
fi
# _CHECKLIST_STATUS=1: stage is unchecked (expected)

BRANCH=$(git branch --show-current)
[ "$BRANCH" = "$FEATURE_BRANCH" ] \
    || fail wrong_branch "expected branch ${FEATURE_BRANCH} but found '${BRANCH}'; stage not published"

[ "$(git rev-list --count "${STAGE_BASE_SHA}..HEAD")" -gt 0 ] \
    || fail no_commit "worker made no commit for ${EPIC_KEY}/${STAGE_NUM}; stage not published"

git fetch -q origin "$FEATURE_BRANCH" \
    || fail fetch_failed "could not fetch ${FEATURE_BRANCH}; stage not published"

if git merge-base --is-ancestor HEAD "origin/${FEATURE_BRANCH}"; then
    # The commits are already public, so they can't be folded without a force push.
    echo "publish-stage: WARNING: ${EPIC_KEY}/${STAGE_NUM} was already pushed; leaving its commits as they are" >&2
else
    # --- 2. Fold -------------------------------------------------------------
    _TRAILER="Epic-Stage: ${EPIC_KEY}/${STAGE_NUM}"
    MESSAGE=$(git log --reverse --no-merges --format=%B "${STAGE_BASE_SHA}..HEAD" \
        | git interpret-trailers --if-exists replace --trailer "$_TRAILER")
    ORIG_SHA=$(git rev-parse HEAD)
    # commit-tree leaves the index and working tree alone, so stray uncommitted files stay uncommitted.
    STAGE_COMMIT=$(git commit-tree "HEAD^{tree}" -p "$STAGE_BASE_SHA" <<< "$MESSAGE") \
        || fail commit_failed "could not create the stage commit for ${EPIC_KEY}/${STAGE_NUM}"
    git update-ref HEAD "$STAGE_COMMIT" "$ORIG_SHA" \
        || fail commit_failed "could not create the stage commit for ${EPIC_KEY}/${STAGE_NUM}"

    # --- 3. Push -------------------------------------------------------------
    # The draft PR is open while stages run, so a human may have pushed to the branch meanwhile.
    if ! git merge-base --is-ancestor "origin/${FEATURE_BRANCH}" HEAD; then
        if ! git rebase -q --autostash "origin/${FEATURE_BRANCH}" >&2; then
            git rebase --abort >&2 || true
            fail rebase_conflict "stage commit for ${EPIC_KEY}/${STAGE_NUM} conflicts with new commits on ${FEATURE_BRANCH}"
        fi
    fi
    git push -q origin "HEAD:refs/heads/${FEATURE_BRANCH}" >&2 \
        || fail push_failed "could not push ${FEATURE_BRANCH}"
fi

# Not fatal: the next stage retries, and run-finalizer.py opens the PR if none exists by the end.
PR_URL=$("${SCRIPT_DIR}/ensure-epic-pr.sh" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER") || {
    echo "publish-stage: WARNING: could not open the draft PR for ${FEATURE_BRANCH}" >&2
    PR_URL=""
}

# --- 4. Tick the checklist ---------------------------------------------------
# The push comes first: a stage is only ticked once its commit is on the feature branch.
"${SCRIPT_DIR}/gh-checklist.sh" tick "$REPO" "$GH_ISSUE_NUMBER" "$STAGE_NUM" >&2 \
    || fail tick_failed "pushed ${EPIC_KEY}/${STAGE_NUM} but could not tick the checklist"

# Check if all stages are now done. An empty result means yes, so a failed read must not look like one.
if ! FIRST_UNCHECKED=$("${SCRIPT_DIR}/gh-checklist.sh" first-unchecked "$REPO" "$GH_ISSUE_NUMBER"); then
    # Nothing else moves a finished epic on, so if this may be the last stage a human has to know.
    [ -n "$MORE_STAGES" ] \
        || fail checklist_read_failed "published ${EPIC_KEY}/${STAGE_NUM} but could not check whether all stages are done; if they are, replace state:implementing with state:awaiting-final-review"
    echo "publish-stage: WARNING: could not read the checklist of ${EPIC_KEY} after ticking stage ${STAGE_NUM}" >&2
    FIRST_UNCHECKED="unknown"
fi

if [ -z "$FIRST_UNCHECKED" ]; then
    # All stages done — transition to awaiting-final-review.
    "${SCRIPT_DIR}/gh-state-label.sh" set "$REPO" "$GH_ISSUE_NUMBER" state:awaiting-final-review >&2 \
        || echo "publish-stage: WARNING: could not set state:awaiting-final-review for ${EPIC_KEY}" >&2
    "${SCRIPT_DIR}/gh-state-label.sh" remove "$REPO" "$GH_ISSUE_NUMBER" state:implementing >&2 \
        || echo "publish-stage: WARNING: could not remove state:implementing for ${EPIC_KEY}" >&2
fi

# Release the claim only when no further stage follows in this job.
if [ -z "$MORE_STAGES" ]; then
    "${SCRIPT_DIR}/gh-claim-stage.sh" release "$REPO" "$GH_ISSUE_NUMBER" >&2 \
        || echo "publish-stage: WARNING: could not release stage claim for ${EPIC_KEY}" >&2
fi

emit success "" "" "published ${EPIC_KEY}/${STAGE_NUM} to ${FEATURE_BRANCH}" "" "$PR_URL"
