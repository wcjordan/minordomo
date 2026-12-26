#!/usr/bin/env bats
# Tests for shared/publish-stage.sh and shared/push-partial-work.sh, using a real git remote.

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PUBLISH="$REPO_ROOT/shared/publish-stage.sh"
    export CALLS="$BATS_TEST_TMPDIR/calls.log" STATUS_FILE="$BATS_TEST_TMPDIR/status"
    export GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com
    export BEADS_TASK_ID=mdm-1.1 EPIC_KEY=mdm-1 FEATURE_BRANCH=feature/mdm-1 BASE_BRANCH=main
    export REPO=myrepo GH_ISSUE_NUMBER=7
    : > "$CALLS"
    echo in_progress > "$STATUS_FILE"

    local mocks="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$mocks"
    cat > "$mocks/bd" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
    show) echo "[{\"id\":\"$2\",\"status\":\"$(cat "$STATUS_FILE")\",\"title\":\"${TASK_TITLE:-}\"}]" ;;
    update|close) echo "bd $*" >> "$CALLS"; [ "$1" != "${BD_FAIL:-}" ] ;;
esac
MOCK
    cat > "$mocks/gh" <<'MOCK'
#!/usr/bin/env bash
case "$1 $2" in
    "pr list") echo "${PR_LIST:-[]}" ;;
    "issue view") echo '{"title":"Add widgets"}' ;;
    "pr create") echo "gh $*" >> "$CALLS"; [ -z "${GH_FAIL:-}" ] || exit 1; echo "https://github.com/wcjordan/myrepo/pull/9" ;;
    *) exit 1 ;;
esac
MOCK
    chmod +x "$mocks/bd" "$mocks/gh"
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

@test "publishes one commit, opens a draft PR, then claims the next stage before closing this one" {
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT" mdm-1.2
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 1 ]
    [ "$(git -C "$REMOTE" log -1 --format='%s' "$FEATURE_BRANCH")" = "Add a" ]
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -qx "Beads-Task: mdm-1.1"
    grep -q -- "pr create --draft .*--base main --head feature/mdm-1 --title Add widgets" "$CALLS"
    [ "$(grep '^bd' "$CALLS")" = "$(printf 'bd update mdm-1.2 --claim\nbd close mdm-1.1')" ]
    echo "$output" | python3 -c "
import json, sys
log = json.load(sys.stdin)
assert log['status'] == 'success' and log['errors'] == []
assert log['steps'][0]['pr_url'].endswith('/pull/9')"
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

@test "a second stage adds its own commit and reuses the open PR" {
    commit a.txt a "Stage one"
    "$PUBLISH" "$BASE" "$REPORT" mdm-1.2
    : > "$CALLS"
    local base2; base2=$(git rev-parse HEAD)
    commit b.txt b "Stage two"
    export BEADS_TASK_ID=mdm-1.2 PR_LIST='[{"number":9,"url":"u","state":"OPEN","isDraft":true}]'
    run --separate-stderr "$PUBLISH" "$base2" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 2 ]
    ! grep -q "pr create" "$CALLS"
    [[ "$output" != *pr_url* ]]
}

@test "worker-reported failure: nothing reaches the feature branch, work is saved, bead stays open" {
    commit a.txt a "Half done"
    echo '{"status": "failure", "errors": ["tests failed"]}' > "$REPORT"
    run "$PUBLISH" "$BASE" "$REPORT" mdm-1.2
    [ "$status" -eq 1 ]
    [ "$(remote_count)" -eq 0 ]
    [[ "$(partial_branches)" == partial/mdm-1.1-* ]]
    [ ! -s "$CALLS" ]
}

@test "bead reset by the worker: stage is not published" {
    commit a.txt a "Half done"
    echo open > "$STATUS_FILE"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [ "$(remote_count)" -eq 0 ]
    [ ! -s "$CALLS" ]
}

@test "no commit: fails and does not close the bead" {
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 1 ]
    [[ "$output" == *"made no commit"* ]]
    [ ! -s "$CALLS" ]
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
    ! grep -q close "$CALLS"
}

@test "stage already pushed by the worker: still advances beads" {
    commit a.txt a "Add a"
    git push -q origin "$FEATURE_BRANCH"
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    grep -q "bd close mdm-1.1" "$CALLS"
}

@test "draft PR cannot be opened: stage is still published" {
    commit a.txt a "Add a"
    export GH_FAIL=1
    run "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    [ "$(remote_count)" -eq 1 ]
    grep -q "bd close mdm-1.1" "$CALLS"
}

@test "next stage cannot be claimed: this stage is closed but the run stops" {
    commit a.txt a "Add a"
    export BD_FAIL=update
    run "$PUBLISH" "$BASE" "$REPORT" mdm-1.2
    [ "$status" -eq 1 ]
    grep -q "bd close mdm-1.1" "$CALLS"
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

@test "uses Epic-Stage trailer when EPIC_KEY and STAGE_NUM are both derivable" {
    export TASK_TITLE="Stage 1: Add widgets"
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -qx "Epic-Stage: mdm-1/1"
    ! git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -q "^Beads-Task:"
}

@test "falls back to Beads-Task trailer when bead title has no Stage N prefix" {
    # TASK_TITLE is not set → bd show returns no title → STAGE_NUM="" → old trailer
    commit a.txt a "Add a"
    run --separate-stderr "$PUBLISH" "$BASE" "$REPORT"
    [ "$status" -eq 0 ]
    git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -qx "Beads-Task: mdm-1.1"
    ! git -C "$REMOTE" log -1 --format=%B "$FEATURE_BRANCH" | grep -q "^Epic-Stage:"
}

@test "push-partial-work: uses EPIC_KEY-STAGE_NUM naming when both are set" {
    export STAGE_NUM=3
    echo wip > wip.txt
    run "$REPO_ROOT/shared/push-partial-work.sh" "tried x"
    [ "$status" -eq 0 ]
    [[ "$output" == partial/mdm-1-3-* ]]
}
