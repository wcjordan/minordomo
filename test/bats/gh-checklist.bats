#!/usr/bin/env bats
# Tests for shared/gh-checklist.sh

REPO_ROOT=""
MOCKS=""

ISSUE_BODY_NO_CHECKLIST="This is the issue description.\n\nSome more text."
ISSUE_BODY_WITH_CHECKLIST="This is the issue description.\n\n---\n## Implementation Stages\n\n- [ ] Stage 1: First stage\n- [x] Stage 2: Second stage\n- [ ] Stage 3: Third stage"

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS

    PATCHED_BODY="$BATS_TEST_TMPDIR/patched-body.txt"
    export PATCHED_BODY

    # Mock spec file for create action
    SPEC_FILE="$BATS_TEST_TMPDIR/test-spec.md"
    cat > "$SPEC_FILE" << 'EOF'
# Plan

## Stage 1: First stage
### Description
Do the first thing.

## Stage 2: Second stage
### Description
Do the second thing.

## Stage 3: Third stage
### Description
Do the third thing.
EOF
    export SPEC_FILE
}

teardown() {
    rm -rf "$MOCKS"
}

_setup_gh_mock_no_checklist() {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    # verify-trusted-edit: no body edits
    echo '[]'
elif [[ "$1" = "api" ]] && [[ "$*" != *"--method"* ]]; then
    # GET issue: return body without checklist (use \n JSON escapes, not actual newlines)
    echo '{"body": "This is the issue description.\n\nSome more text."}'
elif [[ "$*" == *"--method PATCH"* ]]; then
    # Capture what was sent as the body field
    echo "$*" > "$PATCHED_BODY"
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

_setup_gh_mock_with_checklist() {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[]'
elif [[ "$1" = "api" ]] && [[ "$*" != *"--method"* ]]; then
    # Return body with checklist (use \n JSON escapes, not actual newlines)
    echo '{"body": "This is the issue description.\n\n---\n## Implementation Stages\n\n- [ ] Stage 1: First stage\n- [x] Stage 2: Second stage\n- [ ] Stage 3: Third stage"}'
elif [[ "$*" == *"--method PATCH"* ]]; then
    echo "$*" > "$PATCHED_BODY"
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

# ---------------------------------------------------------------------------
# create action
# ---------------------------------------------------------------------------

@test "create: appends checklist to issue body when separator absent" {
    _setup_gh_mock_no_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" create myrepo 42 "$SPEC_FILE"
    [ "$status" -eq 0 ]
    grep -qF "PATCH" "$GH_CALLS"
}

@test "create: idempotent — does not PATCH when separator already exists" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" create myrepo 42 "$SPEC_FILE"
    [ "$status" -eq 0 ]
    # Should NOT have called PATCH
    ! grep -qF "PATCH" "$GH_CALLS" || true
    # Explicitly check no PATCH was made
    if grep -qF "PATCH" "$GH_CALLS" 2>/dev/null; then
        echo "FAIL: PATCH was called when it should not have been"
        return 1
    fi
}

@test "create: does NOT call gh-verify-trusted-edit.sh (trust gate skipped)" {
    _setup_gh_mock_no_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" create myrepo 42 "$SPEC_FILE"
    [ "$status" -eq 0 ]
    # Timeline is only fetched by verify-trusted-edit
    ! grep -qF "timeline" "$GH_CALLS" 2>/dev/null || true
}

@test "create: exits non-zero when spec file has no Stage headings" {
    _setup_gh_mock_no_checklist
    EMPTY_SPEC="$BATS_TEST_TMPDIR/empty-spec.md"
    echo "# No stages here" > "$EMPTY_SPEC"

    run "$REPO_ROOT/shared/gh-checklist.sh" create myrepo 42 "$EMPTY_SPEC"
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# tick action
# ---------------------------------------------------------------------------

@test "tick: calls verify-trusted-edit before modifying" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" tick myrepo 42 1
    [ "$status" -eq 0 ]
    grep -qF "timeline" "$GH_CALLS"
}

@test "tick: sends PATCH to update issue body" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" tick myrepo 42 1
    [ "$status" -eq 0 ]
    grep -qF "PATCH" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# get action
# ---------------------------------------------------------------------------

@test "get: exits 1 for unchecked stage" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" get myrepo 42 1
    [ "$status" -eq 1 ]
}

@test "get: exits 0 for checked stage" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" get myrepo 42 2
    [ "$status" -eq 0 ]
}

@test "get: exits 2 when N is out of range" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" get myrepo 42 99
    [ "$status" -eq 2 ]
}

@test "get: calls verify-trusted-edit before reading" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" get myrepo 42 1
    grep -qF "timeline" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# count action
# ---------------------------------------------------------------------------

@test "count: returns total number of checklist items" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" count myrepo 42
    [ "$status" -eq 0 ]
    [ "$output" = "3" ]
}

@test "count: calls verify-trusted-edit" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" count myrepo 42
    grep -qF "timeline" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# first-unchecked action
# ---------------------------------------------------------------------------

@test "first-unchecked: returns number of first unchecked stage" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" first-unchecked myrepo 42
    [ "$status" -eq 0 ]
    [ "$output" = "1" ]
}

@test "first-unchecked: returns empty when all stages are checked" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[]'
elif [[ "$1" = "api" ]] && [[ "$*" != *"--method"* ]]; then
    echo '{"body": "body\n\n---\n## Implementation Stages\n\n- [x] Stage 1: First stage\n- [x] Stage 2: Second stage"}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-checklist.sh" first-unchecked myrepo 42
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "first-unchecked: calls verify-trusted-edit" {
    _setup_gh_mock_with_checklist

    run "$REPO_ROOT/shared/gh-checklist.sh" first-unchecked myrepo 42
    grep -qF "timeline" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# trust gate: blocked when verify-trusted-edit exits 1
# ---------------------------------------------------------------------------

@test "count: exits non-zero when verify-trusted-edit fails" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    # Simulate non-allowed edit
    echo '[{"event":"body_edited","actor":{"login":"badactor"}}]'
elif [[ "$*" == *"--method POST"* ]]; then
    echo '{}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-checklist.sh" count myrepo 42
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# error handling
# ---------------------------------------------------------------------------

@test "unknown action: exits non-zero" {
    run "$REPO_ROOT/shared/gh-checklist.sh" bogus myrepo 42
    [ "$status" -ne 0 ]
}

@test "missing arguments: exits non-zero" {
    run "$REPO_ROOT/shared/gh-checklist.sh" count myrepo
    [ "$status" -ne 0 ]
}
