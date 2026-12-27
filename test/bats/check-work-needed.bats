#!/usr/bin/env bats
# Tests for shared/check-work-needed.py. Each fixture is a file the bd/gh stubs read, so a test
# only writes the state it cares about; the default state is "nothing to do".

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/check-work-needed.py"
    export S="$BATS_TEST_TMPDIR/state"
    mkdir -p "$S" "$BATS_TEST_TMPDIR/mocks"
    for f in issues impl_epics; do echo '[]' > "$S/$f"; done
    : > "$S/awaiting_final_review"
    echo '{"labels":[]}' > "$S/labels"
    # Output of gh api after its --jq filter: one item per line, or nothing.
    for f in merged planning_issues plan_awaiting_review; do : > "$S/$f"; done
    echo '[]' > "$S/epic_prs"

    cat > "$BATS_TEST_TMPDIR/mocks/bd" <<'MOCK'
#!/usr/bin/env bash
case "$*" in
    "list --status=in_progress --json") echo '[]' ;;
    "list --json") echo '[]' ;;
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
    "pr list "*"--head feature/"*" --state all"*) cat "$S/epic_prs" ;;
    "api "*"/contents/"*) [ -f "$S/spec_exists" ] ;;
    "api --method POST "*"/labels"*) ;;
    "api /repos/wcjordan/"*"/labels?"*) ;;
    "api /repos/wcjordan/chalk/issues?labels=state:planning"*) cat "$S/planning_issues" ;;
    "api /repos/wcjordan/chalk/issues?labels=state:plan-awaiting-review"*) cat "$S/plan_awaiting_review" ;;
    "api /repos/wcjordan/chalk/issues?labels=state:awaiting-final-review"*) cat "$S/awaiting_final_review" ;;
    "api /repos/wcjordan/"*"/issues?labels="*) ;;
    "api /repos/wcjordan/chalk/issues/7") cat "$S/planning_issues" "$S/plan_awaiting_review" ;;
    "api /repos/wcjordan/chalk/issues/9") cat "$S/awaiting_final_review" ;;
    "api /repos/wcjordan/chalk/git/matching-refs/"*) ;;
    "api /repos/wcjordan/chalk/pulls?base=feature/chalk-my_epic-7&"*) cat "$S/merged" ;;
    *) echo "mock gh: unhandled: $*" >&2; exit 1 ;;
esac
MOCK
    # gh-list-impl-ready.sh uses shutil.which so these PATH-based mocks are found.
    # Returns $S/impl_epics for 'state:implementing'; $S/awaiting_final_review for that label; empty for others.
    cat > "$BATS_TEST_TMPDIR/mocks/gh-list-epics.sh" <<'MOCK'
#!/usr/bin/env bash
[ "$2" = "state:implementing" ] && cat "$S/impl_epics" && exit 0
[ "$2" = "state:awaiting-final-review" ] && cat "$S/awaiting_final_review" && exit 0
echo '[]'
MOCK
    cat > "$BATS_TEST_TMPDIR/mocks/gh-claim-stage.sh" <<'MOCK'
#!/usr/bin/env bash
# is-claimed: not claimed by default
[ "$1" = "is-claimed" ] && exit 1 || exit 0
MOCK
    cat > "$BATS_TEST_TMPDIR/mocks/gh-checklist.sh" <<'MOCK'
#!/usr/bin/env bash
# first-unchecked: return stage 1 by default (meaning one unchecked stage exists)
[ "$1" = "first-unchecked" ] && echo "1" || exit 0
MOCK

    chmod +x "$BATS_TEST_TMPDIR"/mocks/*
    export PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
}

issue() { echo "[{\"number\":5,\"title\":\"T\",\"url\":\"u\",\"author\":{\"login\":\"$1\"},\"labels\":[$2]}]" > "$S/issues"; }
assert_skip() { run python3 "$SCRIPT"; echo "$output"; [ "$status" -eq 1 ]; [[ "$output" == *'"action": "exit"'* ]]; }
assert_proceed() { run python3 "$SCRIPT"; echo "$output"; [ "$status" -eq 0 ]; [[ "$output" == *"$1"* ]]; [[ "$output" != *warnings* ]]; }

@test "nothing anywhere: skip" { assert_skip; }

@test "step 3: new issue: proceed" { issue wcjordan ''; assert_proceed "new issue chalk#5"; }
@test "step 3: ingested issue: skip" { issue wcjordan '{"name":"pipeline-ingested"}'; assert_skip; }
@test "step 3: backlog issue: skip" { issue wcjordan '{"name":"backlog"}'; assert_skip; }
@test "step 3: issue from an unknown author: skip" { issue stranger ''; assert_skip; }

@test "step 8: ready stage: proceed" {
    echo '[{"number":10,"title":"Add feature","epic_key":"chalk-add_feature-10","priority":2,"needs_input":false}]' > "$S/impl_epics"
    assert_proceed "chalk#10 (stage 1) can be launched"
}
@test "step 8: ready stage awaiting input: skip" {
    echo '[{"number":10,"title":"Add feature","epic_key":"chalk-add_feature-10","priority":2,"needs_input":true}]' > "$S/impl_epics"
    assert_skip
}

# Helper: write one awaiting-final-review issue to the fixture in raw GH API JSON format.
# resolve-epic-key.sh called by gh-list-epics.sh will derive epic_key "chalk-my_story-9" from title "My story".
awaiting_epic() {
    echo "{\"number\":9,\"title\":\"My story\",\"user\":{\"login\":\"${1:-wcjordan}\"},\"labels\":[{\"name\":\"state:awaiting-final-review\"}]}" \
        > "$S/awaiting_final_review"
}

@test "step 9: awaiting-final-review epic, draft PR: proceed" {
    awaiting_epic
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":true}]' > "$S/epic_prs"
    assert_proceed "needs finalizing"
}
@test "step 9: awaiting-final-review epic, no PR: proceed" {
    awaiting_epic
    assert_proceed "needs finalizing"
}
@test "step 9: awaiting-final-review epic, PR marked ready by hand but planning docs remain: proceed" {
    awaiting_epic; touch "$S/spec_exists"
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":false}]' > "$S/epic_prs"
    assert_proceed "needs finalizing"
}
@test "step 9: awaiting-final-review epic, finalized PR awaiting review: skip" {
    awaiting_epic
    echo '[{"number":9,"url":"u","state":"OPEN","isDraft":false}]' > "$S/epic_prs"
    assert_skip
}
@test "step 10: awaiting-final-review epic, PR merged: proceed" {
    awaiting_epic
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
@test "step 5: higher-priority impl work is launchable, planning deferred: proceed for impl" {
    # Planning (P2) is deferred because P0 impl is ready. The run still proceeds to launch impl.
    epic planning_issues state:planning
    echo '[{"number":10,"title":"High pri","epic_key":"chalk-high_pri-10","priority":0,"needs_input":false}]' > "$S/impl_epics"
    assert_proceed "chalk#10 (stage 1) can be launched"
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
