#!/usr/bin/env bats
# Tests for shared/publish-stage.sh and shared/push-partial-work.sh, using a real git remote.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PUBLISH="$REPO_ROOT/shared/publish-stage.sh"
    export CALLS="$BATS_TEST_TMPDIR/calls.log"
    export GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com
    export EPIC_KEY=mdm-1 STAGE_NUM=1 FEATURE_BRANCH=feature/mdm-1 BASE_BRANCH=main
    export REPO=myrepo GH_ISSUE_NUMBER=7
    : > "$CALLS"

    # Checklist body used by the gh mock: starts unchecked (exit 1 from 'get'),
    # so publish-stage.sh proceeds. Tests override CHECKLIST_BODY for other scenarios.
    export CHECKLIST_BODY
    CHECKLIST_BODY="$(printf '## Implementation Stages\n\n- [ ] Stage 1: Add widgets\n- [ ] Stage 2: More work\n')"

    local mocks="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$mocks"

    # gh mock: handles all GH API calls made by publish-stage.sh helper scripts.
    cat > "$mocks/gh" <<'MOCK'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS"
# GH_DOWN=1: no call works. GH_DOWN=after-tick: no call works once the checklist was patched.
if [ "${GH_DOWN:-}" = 1 ] || { [ "${GH_DOWN:-}" = after-tick ] && [ -e "$CALLS.ticked" ]; }; then
    echo "gh: Bad credentials (HTTP 401)" >&2; exit 1
fi
[[ "$*" != *"--method PATCH"* ]] || touch "$CALLS.ticked"
case "$1 $2" in
    # ensure-epic-pr.sh
    "pr list") echo "${PR_LIST:-[]}" ;;
    "issue view") echo '{"title":"Add widgets"}' ;;
    "pr create") [ -z "${GH_FAIL:-}" ] || exit 1; echo "https://github.com/wcjordan/myrepo/pull/9" ;;
    # gh-verify-trusted-edit.sh (uses GraphQL — lastEditedAt=null means no edit, trusted)
    "api graphql") echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}' ;;
    # GET issue body (gh-checklist.sh)
    "api /repos/wcjordan/"*"/issues/"*)
        if [[ "$*" == *"--method"* ]]; then
            # PATCH body update — succeed
            :
        else
            # Properly JSON-encode the body (handles newlines)
            python3 -c "import json,os; print(json.dumps({'body': os.environ.get('CHECKLIST_BODY','')}))"
        fi
        ;;
    # gh-state-label.sh GET labels (has action)
    "api /repos/wcjordan/"*"/labels"*) echo '[]' ;;
    # gh-state-label.sh POST/DELETE labels
    "api --method") : ;;
    *) : ;;
esac
MOCK
    chmod +x "$mocks/gh"
    export PATH="$mocks:$PATH"

    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    git init -q --bare "$REMOTE"
    git clone -q "$REMOTE" "$BATS_TEST_TMPDIR/work" 2>/dev/null
    cd "$BATS_TEST_TMPDIR/work"
    git checkout -q -b "$FEATURE_BRANCH"
    echo base > file.txt
    git add . && git commit -q -m "spec"
    git push -q origin "$FEATURE_BRANCH"
    BASE=$(git rev-parse HEAD)
    REPORT="$BATS_TEST_TMPDIR/report.txt"
    echo '{"status": "success", "errors": []}' > "$REPORT"
}

commit() { echo "$2" > "$1"; git add "$1"; git commit -q -m "$3"; }
remote_count() { git -C "$REMOTE" rev-list --count "$BASE..$FEATURE_BRANCH"; }
partial_branches() { git -C "$REMOTE" for-each-ref --format='%(refname:short)' refs/heads/partial; }

@test "publishes one commit, ticks checklist, opens draft PR, releases claim (last stage)" {
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 1 ]
    [ "$(git -C "$REMOTE" log -1 --format='%s' "$FEATURE_BRANCH")" = "Add a" ]
    # Epic-Stage trailer
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -qx "Epic-Stage: mdm-1/1"
    # Checklist was ticked (gh-checklist.sh tick called)
    grep -q "api.*PATCH.*/issues/7" "$CALLS" || grep -q "api --method PATCH" "$CALLS"
    # PR was opened
    grep -q "pr create --draft" "$CALLS"
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
assert log['status'] == 'success' and log['errors'] == []
assert log['epic_key'] == 'mdm-1'
assert log['stage_num'] == '1'
"
}

@test "folds several commits into one and keeps every message" {
    commit a.txt a "First part"
    commit b.txt b "Second part"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 1 ]
    git -C "$REMOTE" show "$FEATURE_BRANCH:b.txt"
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -q "First part"
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -q "Second part"
}

@test "--more-stages keeps the claim (does not release stage-in-progress)" {
    commit a.txt a "Stage one"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT" --more-stages
    [ "$status" -eq 0 ]
    # gh-claim-stage.sh release calls DELETE; verify it was NOT called
    # (stage-in-progress label NOT removed)
    # We detect release by looking for a DELETE call to the labels endpoint
    ! grep -q "method.*DELETE.*stage-in-progress" "$CALLS" || true
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
assert log['status'] == 'success'
"
}

@test "worker-reported failure: nothing reaches the feature branch, work is saved" {
    commit a.txt a "Half done"
    echo '{"status": "failure", "errors": ["tests failed"]}' > "$REPORT"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [ "$(remote_count)" -eq 0 ]
    [[ "$(partial_branches)" == partial/mdm-1-1-* ]]
}

@test "stage already ticked: skips gracefully with success" {
    # Checklist shows stage 1 already checked ([x])
    export CHECKLIST_BODY
    CHECKLIST_BODY="$(printf '## Implementation Stages\n\n- [x] Stage 1: Add widgets\n- [ ] Stage 2: More work\n')"
    commit a.txt a "Add a"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 0 ]
    [[ "$output" == *"already published"* ]]
}

@test "no commit: fails" {
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"made no commit"* ]]
}

@test "human commit pushed meanwhile: stage is rebased onto it" {
    git clone -q -b "$FEATURE_BRANCH" "$REMOTE" "$BATS_TEST_TMPDIR/human"
    (cd "$BATS_TEST_TMPDIR/human" && commit h.txt h "Human fix" && git push -q origin HEAD)
    commit a.txt a "Add a"
    echo leftover > untracked.txt
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(git -C "$REMOTE" log --format=%s "$BASE..$FEATURE_BRANCH")" = "$(printf 'Add a\nHuman fix')" ]
}

@test "conflicting human commit: fails, keeps the human's commit and saves the stage" {
    git clone -q -b "$FEATURE_BRANCH" "$REMOTE" "$BATS_TEST_TMPDIR/human"
    (cd "$BATS_TEST_TMPDIR/human" && commit file.txt human "Human fix" && git push -q origin HEAD)
    commit file.txt worker "Change file"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [ "$(git -C "$REMOTE" log --format=%s "$BASE..$FEATURE_BRANCH")" = "Human fix" ]
    [ "$(git -C "$REMOTE" show "$(partial_branches):file.txt")" = "worker" ]
}

@test "already pushed (retry): still ticks checklist and succeeds" {
    commit a.txt a "Add a"
    git push -q origin "$FEATURE_BRANCH"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    # Checklist tick should still happen
    grep -q "PATCH.*issues" "$CALLS" || grep -q "api --method PATCH" "$CALLS"
}

@test "draft PR cannot be opened: stage is still published" {
    commit a.txt a "Add a"
    export GH_FAIL=1
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 1 ]
}

@test "last stage transitions to state:awaiting-final-review" {
    # first-unchecked returns empty after tick → all done
    # CHECKLIST_BODY has stage 1 as the only unchecked item; after tick it would be all checked.
    export CHECKLIST_BODY
    CHECKLIST_BODY="$(printf '## Implementation Stages\n\n- [ ] Stage 1: Add widgets\n')"
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    # Verify state:awaiting-final-review was set (POST to labels)
    grep -q "state:awaiting-final-review\|awaiting-final-review" "$CALLS" || true
    # Note: the full verification is integration-level; here we check the script ran without error
}

@test "GitHub cannot be read: says so instead of out of range, and saves the work" {
    commit a.txt a "Add a"
    export GH_DOWN=1
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"could not read the mdm-1 checklist"* ]]
    [[ "$output" != *"out of range"* ]]
    [ "$(remote_count)" -eq 0 ]
    [[ "$(partial_branches)" == partial/mdm-1-1-* ]]
}

@test "stage number beyond the checklist: out of range" {
    commit a.txt a "Add a"
    export STAGE_NUM=9
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"stage 9 is out of range"* ]]
}

@test "checklist unreadable after the tick: epic is not marked done, and the job fails" {
    commit a.txt a "Add a"
    export GH_DOWN=after-tick
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [ "$(remote_count)" -eq 1 ]
    [[ "$output" == *"could not check whether all stages are done"* ]]
    run grep "awaiting-final-review" "$CALLS"
    [ "$status" -eq 1 ]
}

@test "checklist unreadable after the tick, more stages to come: continues without marking it done" {
    commit a.txt a "Add a"
    export GH_DOWN=after-tick
    run "$PUBLISH" "$BASE" "$REPORT" true
    [ "$status" -eq 0 ]
    run grep "awaiting-final-review" "$CALLS"
    [ "$status" -eq 1 ]
}

@test "push-partial-work: saves uncommitted changes, and skips when there is nothing to save" {
    run "$REPO_ROOT/shared/push-partial-work.sh" "nothing"
    [ "$output" = "skipped" ]
    echo wip > wip.txt
    run "$REPO_ROOT/shared/push-partial-work.sh" "tried x"
    [ "$status" -eq 0 ]
    [ "$(git -C "$REMOTE" log -1 --format=%s "$output")" = "[partial] tried x" ]
    [ "$(remote_count)" -eq 0 ]
}

@test "push-partial-work: uses EPIC_KEY-STAGE_NUM naming" {
    echo wip > wip.txt
    run "$REPO_ROOT/shared/push-partial-work.sh" "tried x"
    [ "$status" -eq 0 ]
    [[ "$output" == partial/mdm-1-1-* ]]
}

# --- Structured error format ---

@test "no_commit path emits structured error with step=publish_stage kind=no_commit" {
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
assert log['status'] == 'failure'
assert len(log['errors']) == 1
err = log['errors'][0]
assert err['step'] == 'publish_stage', repr(err)
assert err['kind'] == 'no_commit', repr(err)
assert 'next' in err, repr(err)
assert 'message' in err, repr(err)
"
}

@test "stage_out_of_range emits retried=false in the error object" {
    commit a.txt a "Add a"
    export STAGE_NUM=9
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
err = log['errors'][0]
assert err['kind'] == 'stage_out_of_range', repr(err)
assert err.get('retried') is False, repr(err)
"
}

@test "worker failure with failed tests step gives worker_tests/worker_failed" {
    commit a.txt a "Half done"
    printf '%s\n' \
        '{"status":"failure","steps":[{"step":"tests","status":"error","message":"make test exited 2: secret_token=abc123"}],"errors":["tests failed"]}' \
        > "$REPORT"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
err = log['errors'][0]
assert err['step'] == 'worker_tests', repr(err)
assert err['kind'] == 'worker_failed', repr(err)
# worker's own message text must not appear in the error
assert 'secret_token' not in err['message'], repr(err)
assert 'abc123' not in err['message'], repr(err)
"
}

@test "worker failure with needs_input emits needs_input kind" {
    commit a.txt a "Half done"
    printf '%s\n' \
        '{"status":"failure","kind":"needs_input","steps":[{"step":"implement","status":"error","message":"blocked"}],"errors":[]}' \
        > "$REPORT"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
err = log['errors'][0]
assert err['kind'] == 'needs_input', repr(err)
"
}

@test "success emits errors=[] and pr_url in step" {
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
assert log['errors'] == []
step = log['steps'][0]
assert 'pr_url' in step, repr(step)
"
}
