#!/usr/bin/env bats
# Tests for shared/check-work-needed.py. Each fixture is a file the bd/gh stubs read, so a test
# only writes the state it cares about; the default state is "nothing to do".

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/check-work-needed.py"
    export S="$BATS_TEST_TMPDIR/state"
    mkdir -p "$S" "$BATS_TEST_TMPDIR/mocks"
    for f in issues open in_progress ready children epic_prs; do echo '[]' > "$S/$f"; done
    echo '{"labels":[]}' > "$S/labels"
    # Output of gh api after its --jq filter: one item per line, or nothing.
    for f in merged planning_issues plan_awaiting_review; do : > "$S/$f"; done

    cat > "$BATS_TEST_TMPDIR/mocks/bd" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    "show s1 --json") echo '[{"id":"s1","title":"Story: X","description":"GH Issue: https://github.com/wcjordan/chalk/issues/5"}]' ;;
    "show "*) echo "[{\"id\":\"$2\",\"title\":\"child\",\"parent\":\"s1\"}]" ;;
    "ready --json") cat "$S/ready" ;;
    "list --parent s1 --status=in_progress --json")
        python3 -c "import json;print(json.dumps([t for t in json.load(open('$S/children')) if t['status']=='in_progress']))" ;;
    "list --parent s1 --all --json") cat "$S/children" ;;
    "list --status=in_progress --json") cat "$S/in_progress" ;;
    "list --json") cat "$S/open" ;;
    *) echo "mock bd: unhandled: $*" >&2; exit 1 ;;
esac
MOCK
    cat > "$BATS_TEST_TMPDIR/mocks/gh" <<'MOCK'
#!/usr/bin/env bash
[ -f "$S/gh_down" ] && { echo "HTTP 502" >&2; exit 1; }
case "$*" in
    "issue list --repo wcjordan/chalk "*) cat "$S/issues" ;;
    "issue list "*) echo '[]' ;;
    "issue view 5 --repo wcjordan/chalk "*) cat "$S/labels" ;;
    "issue view 7 --repo wcjordan/chalk "*) cat "$S/labels" ;;
    "pr list "*"--head feature/s1 --state all"*) cat "$S/epic_prs" ;;
    "api "*"/contents/"*) [ -f "$S/spec_exists" ] ;;
    "api --method POST "*"/labels"*) ;;
    "api /repos/wcjordan/"*"/labels?"*) ;;
    "api /repos/wcjordan/chalk/issues?labels=state:planning"*) cat "$S/planning_issues" ;;
    "api /repos/wcjordan/chalk/issues?labels=state:plan-awaiting-review"*) cat "$S/plan_awaiting_review" ;;
    "api /repos/wcjordan/"*"/issues?labels="*) ;;
    "api /repos/wcjordan/chalk/issues/7") cat "$S/planning_issues" "$S/plan_awaiting_review" ;;
    "api /repos/wcjordan/chalk/git/matching-refs/"*) ;;
    "api /repos/wcjordan/chalk/pulls?base=feature/chalk-my_epic-7&"*) cat "$S/merged" ;;
    *) echo "mock gh: unhandled: $*" >&2; exit 1 ;;
esac
MOCK
    chmod +x "$BATS_TEST_TMPDIR"/mocks/*
    export PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
}

issue() { echo "[{\"number\":5,\"title\":\"T\",\"url\":\"u\",\"author\":{\"login\":\"$1\"},\"labels\":[$2]}]" > "$S/issues"; }
assert_skip() { run python3 "$SCRIPT"; echo "$output"; [ "$status" -eq 1 ]; [[ "$output" == *'"action": "exit"'* ]]; }
assert_proceed() { run python3 "$SCRIPT"; echo "$output"; [ "$status" -eq 0 ]; [[ "$output" == *"$1"* ]]; [[ "$output" != *warnings* ]]; }

STORY='[{"id":"s1","title":"Story: X"}]'
CLOSED='[{"id":"s1.1","title":"Stage 1: A","status":"closed"}]'

@test "nothing anywhere: skip" { assert_skip; }

@test "step 3: new issue: proceed" { issue wcjordan ''; assert_proceed "new issue chalk#5"; }
@test "step 3: ingested issue: skip" { issue wcjordan '{"name":"pipeline-ingested"}'; assert_skip; }
@test "step 3: backlog issue: skip" { issue wcjordan '{"name":"backlog"}'; assert_skip; }
@test "step 3: issue from an unknown author: skip" { issue stranger ''; assert_skip; }

@test "step 8: ready stage: proceed" {
    echo '[{"id":"s1.1","title":"Stage 1: A","priority":2,"parent":"s1"}]' > "$S/ready"
    assert_proceed "stage s1.1 can be launched"
}
@test "step 8: ready stage awaiting input: skip" {
    echo '[{"id":"s1.1","title":"Stage 1: A","priority":2,"parent":"s1"}]' > "$S/ready"
    echo '{"labels":[{"name":"needs-input"}]}' > "$S/labels"
    assert_skip
}

@test "step 9: stages done, draft PR: proceed" {
    echo "$STORY" > "$S/open"; echo "$CLOSED" > "$S/children"
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":true}]' > "$S/epic_prs"
    assert_proceed "needs finalizing"
}
@test "step 9: stages done, no PR: proceed" {
    echo "$STORY" > "$S/open"; echo "$CLOSED" > "$S/children"
    assert_proceed "needs finalizing"
}
@test "step 9: PR marked ready by hand but planning docs remain: proceed" {
    echo "$STORY" > "$S/open"; echo "$CLOSED" > "$S/children"; touch "$S/spec_exists"
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":false}]' > "$S/epic_prs"
    assert_proceed "needs finalizing"
}
@test "step 9: finalized PR awaiting review: skip" {
    echo "$STORY" > "$S/open"; echo "$CLOSED" > "$S/children"
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":false}]' > "$S/epic_prs"
    assert_skip
}
@test "step 9: draft PR while stages are still running: skip" {
    echo "$STORY" > "$S/open"
    echo '[{"id":"s1.1","title":"Stage 1: A","status":"closed"},{"id":"s1.2","title":"Stage 2: B","status":"in_progress"}]' > "$S/children"
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":true}]' > "$S/epic_prs"
    assert_skip
}
@test "step 10: epic PR merged: proceed" {
    echo "$STORY" > "$S/open"; echo "$CLOSED" > "$S/children"
    echo '[{"number":9,"url":"u","state":"MERGED","isDraft":false}]' > "$S/epic_prs"
    assert_proceed "has a merged PR"
}

@test "GitHub unreachable: proceed with warnings" {
    touch "$S/gh_down"
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [[ "$output" == *warnings* ]]
}

epic() { echo "{\"number\":7,\"title\":\"My epic\",\"user\":{\"login\":\"${3:-wcjordan}\"},\"labels\":[{\"name\":\"$2\"}]}" > "$S/$1"; }

@test "step 5: state:planning issue: proceed" {
    epic planning_issues state:planning
    assert_proceed "chalk#7 is ready for planning"
}
@test "step 5: issue awaiting input: skip" {
    epic planning_issues needs-input
    assert_skip
}
@test "step 5: issue from an unknown author: skip" {
    epic planning_issues state:planning stranger
    assert_skip
}
@test "step 5: issue deferred by the priority guard, and that stage is already running: skip" {
    epic planning_issues state:planning
    echo '[{"id":"s1.2","title":"Stage 2: B","priority":0,"parent":"s1"}]' > "$S/ready"
    echo '[{"id":"s1.1","title":"Stage 1: A","status":"in_progress"}]' > "$S/children"
    assert_skip
}
@test "step 6: plan PR merged: proceed" {
    epic plan_awaiting_review state:plan-awaiting-review
    echo merged > "$S/merged"
    assert_proceed "plan PR for chalk#7 merged"
}
@test "step 6: plan PR open or missing: skip" {
    epic plan_awaiting_review state:plan-awaiting-review
    assert_skip
    echo open > "$S/merged"
    assert_skip
}
