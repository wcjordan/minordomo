#!/usr/bin/env bats
# Tests for shared/gh-state-label.sh

REPO_ROOT=""
MOCKS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    # Record all gh api calls for assertion
    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS

    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
# Default: succeed for all calls; return empty JSON array for GET labels
if [ "$1" = "api" ] && [[ "$*" != *"--method"* ]]; then
    # GET request - return labels array
    echo '[{"name":"state:planning"},{"name":"pipeline-ingested"}]'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

teardown() {
    rm -rf "$MOCKS"
}

# ---------------------------------------------------------------------------
# set action
# ---------------------------------------------------------------------------

@test "set: calls POST labels endpoint with correct path" {
    run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
    grep -qF "POST" "$GH_CALLS"
    grep -qF "/repos/wcjordan/myrepo/issues/42/labels" "$GH_CALLS"
    grep -qF "state:planning" "$GH_CALLS"
}

@test "set: succeeds silently (no stdout)" {
    run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42 "pipeline-ingested"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

# ---------------------------------------------------------------------------
# remove action
# ---------------------------------------------------------------------------

@test "remove: calls DELETE labels endpoint with label in path" {
    run "$REPO_ROOT/shared/gh-state-label.sh" remove myrepo 42 "stage-in-progress"
    [ "$status" -eq 0 ]
    grep -qF "DELETE" "$GH_CALLS"
    grep -qF "/repos/wcjordan/myrepo/issues/42/labels/stage-in-progress" "$GH_CALLS"
}

@test "remove: URL-encodes colon in state labels" {
    run "$REPO_ROOT/shared/gh-state-label.sh" remove myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
    grep -qF "state%3Aplanning" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# has action
# ---------------------------------------------------------------------------

@test "has: exits 0 when label is present" {
    run "$REPO_ROOT/shared/gh-state-label.sh" has myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
}

@test "has: exits 1 when label is absent" {
    run "$REPO_ROOT/shared/gh-state-label.sh" has myrepo 42 "state:implementing"
    [ "$status" -eq 1 ]
}

@test "has: calls GET labels endpoint" {
    run "$REPO_ROOT/shared/gh-state-label.sh" has myrepo 42 "pipeline-ingested"
    [ "$status" -eq 0 ]
    grep -qF "/repos/wcjordan/myrepo/issues/42/labels" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# error handling
# ---------------------------------------------------------------------------

@test "unknown action: exits non-zero with message" {
    run "$REPO_ROOT/shared/gh-state-label.sh" flip myrepo 42 "state:planning"
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi "unknown"
}

@test "missing arguments: exits non-zero" {
    run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42
    [ "$status" -ne 0 ]
}

@test "gh api failure on set: exits non-zero" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42 "state:planning"
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# dry-run mode
# ---------------------------------------------------------------------------

@test "set: dry-run exits 0 and makes no POST" {
    MAJORDOMO_DRY_RUN=1 run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
    ! grep -qF "POST" "$GH_CALLS"
}

@test "remove: dry-run exits 0 and makes no DELETE" {
    MAJORDOMO_DRY_RUN=1 run "$REPO_ROOT/shared/gh-state-label.sh" remove myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
    ! grep -qF "DELETE" "$GH_CALLS"
}

@test "has: dry-run still reads labels (unchanged)" {
    MAJORDOMO_DRY_RUN=1 run "$REPO_ROOT/shared/gh-state-label.sh" has myrepo 42 "state:planning"
    [ "$status" -eq 0 ]
    grep -qF "/repos/wcjordan/myrepo/issues/42/labels" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# multi-label set
# ---------------------------------------------------------------------------

@test "set: three labels makes exactly one POST request" {
    run "$REPO_ROOT/shared/gh-state-label.sh" set myrepo 42 "state:planning" "P2" "pipeline-ingested"
    [ "$status" -eq 0 ]
    [ "$(grep -c "POST" "$GH_CALLS")" -eq 1 ]
}
