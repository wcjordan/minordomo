#!/usr/bin/env bats
# Tests for shared/ensure-gh-labels.sh

REPO_ROOT=""
MOCKS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS

    # Default: all label creates succeed
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
echo '{"id":1,"name":"label"}'
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

teardown() {
    rm -rf "$MOCKS"
}

# ---------------------------------------------------------------------------
# Happy path
# ---------------------------------------------------------------------------

@test "creates all 7 pipeline labels" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
    # Verify 7 POST calls were made
    COUNT=$(grep -c "POST" "$GH_CALLS" 2>/dev/null || echo 0)
    [ "$COUNT" -eq 7 ]
}

@test "calls POST /repos/wcjordan/<repo>/labels endpoint" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
    grep -qF "/repos/wcjordan/myrepo/labels" "$GH_CALLS"
}

@test "creates pipeline-ingested label" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
    grep -qF "pipeline-ingested" "$GH_CALLS"
}

@test "creates state:implementing label" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
    grep -qF "state:implementing" "$GH_CALLS"
}

@test "creates state:blocked-untrusted-edit label" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
    grep -qF "state:blocked-untrusted-edit" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# Idempotency: 422 already_exists is swallowed
# ---------------------------------------------------------------------------

@test "skips labels that already exist (422 already_exists)" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
# Simulate already_exists for all labels
echo '{"message":"Validation Failed","errors":[{"resource":"Label","code":"already_exists","field":"name"}]}'
exit 1
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
}

@test "partial success: some labels exist, some are created" {
    CALL_COUNT=0
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
# Fail every other call with already_exists
COUNT_FILE="$GH_CALLS.count"
n=$(cat "$COUNT_FILE" 2>/dev/null || echo 0)
n=$((n+1))
echo "$n" > "$COUNT_FILE"
if [ $((n % 2)) -eq 0 ]; then
    echo '{"message":"Validation Failed","errors":[{"resource":"Label","code":"already_exists","field":"name"}]}'
    exit 1
fi
echo '{"id":1,"name":"label"}'
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Unexpected errors are fatal
# ---------------------------------------------------------------------------

@test "exits non-zero on unexpected gh api error (not 422)" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
echo '{"message":"Not Found","documentation_url":"..."}'
exit 1
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/ensure-gh-labels.sh" myrepo
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# Error handling
# ---------------------------------------------------------------------------

@test "missing argument: exits non-zero" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh"
    [ "$status" -ne 0 ]
}
