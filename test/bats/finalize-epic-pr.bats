#!/usr/bin/env bats
# Tests for shared/finalize-epic-pr.sh and shared/check-stage-pushed.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export CALLS="$BATS_TEST_TMPDIR/calls.log"
    : > "$CALLS"
    echo "The body" > "$BATS_TEST_TMPDIR/body.md"
    mkdir "$BATS_TEST_TMPDIR/mocks"
    cat > "$BATS_TEST_TMPDIR/mocks/gh" <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$CALLS"
case "$*" in
    "pr list "*) echo "$PR_LIST" ;;
    "pr create "*) echo "https://new" ;;
    *"/contents/"*) exit 1 ;;
    *"/commits?"*) [ -z "${API_ERR:-}" ] || { echo "$API_ERR" >&2; exit 1; }; printf 'Add a\n\nEpic-Stage: mdm-1/1\n' ;;
esac
MOCK
    chmod +x "$BATS_TEST_TMPDIR/mocks/gh"
    export PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
}

finalize() { run "$REPO_ROOT/shared/finalize-epic-pr.sh" myrepo main mdm-1 "Add widgets" "$BATS_TEST_TMPDIR/body.md"; }

@test "draft PR: updates title and body, then marks it ready" {
    export PR_LIST='[{"number":9,"url":"https://pr/9","state":"OPEN","isDraft":true}]'
    finalize
    [ "$status" -eq 0 ]
    [ "$output" = "ready https://pr/9" ]
    grep -q "api -X PATCH repos/wcjordan/myrepo/pulls/9 -f title=Add widgets -F body=@" "$CALLS"
    grep -q "pr ready 9 --repo wcjordan/myrepo" "$CALLS"
}

@test "no PR: opens one that is not a draft" {
    export PR_LIST='[]'
    finalize
    [ "$output" = "ready https://new" ]
    ! grep -q -- "--draft" "$CALLS"
}

@test "merged PR: refuses" {
    export PR_LIST='[{"number":9,"url":"u","state":"MERGED","isDraft":false}]'
    finalize
    [ "$status" -eq 1 ]
}

@test "check-stage-pushed: matches the whole stage number only (stage 1 does not match stage 11)" {
    run "$REPO_ROOT/shared/check-stage-pushed.sh" myrepo mdm-1 1
    [ "$status" -eq 0 ]
    run "$REPO_ROOT/shared/check-stage-pushed.sh" myrepo mdm-1 11
    [ "$status" -eq 1 ]
}

@test "check-stage-pushed: missing branch is 'not pushed'; other errors are reported" {
    API_ERR="gh: Not Found (HTTP 404)" run "$REPO_ROOT/shared/check-stage-pushed.sh" myrepo mdm-1 1
    [ "$status" -eq 1 ]
    API_ERR="gh: Bad Gateway (HTTP 502)" run "$REPO_ROOT/shared/check-stage-pushed.sh" myrepo mdm-1 1
    [ "$status" -eq 2 ]
}
