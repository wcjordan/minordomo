#!/usr/bin/env bats
# Tests for shared/gh-verify-trusted-edit.sh

REPO_ROOT=""
MOCKS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS

    # Default: return empty timeline (no body edits)
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
echo '[]'
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

teardown() {
    rm -rf "$MOCKS"
}

# ---------------------------------------------------------------------------
# Happy path: no body edits
# ---------------------------------------------------------------------------

@test "exits 0 when timeline has no body_edited events" {
    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Happy path: last edit by allowed user
# ---------------------------------------------------------------------------

@test "exits 0 when last body_edited event is by an allowed user" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
# GET timeline: return one body_edited event by wcjordan (allowed user)
echo '[{"event":"body_edited","actor":{"login":"wcjordan"}}]'
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 0 ]
}

@test "exits 0 when last edit is by jenkins-flipperkid (also allowed)" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
echo '[{"event":"body_edited","actor":{"login":"jenkins-flipperkid"}}]'
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Blocked: last edit by non-allowed user
# ---------------------------------------------------------------------------

@test "exits 1 when last body_edited event is by a non-allowed user" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[{"event":"body_edited","actor":{"login":"badactor"}}]'
elif [[ "$*" == *"--method POST"* ]] && [[ "$*" == *"labels"* ]]; then
    # label set
    echo '[]'
elif [[ "$*" == *"--method POST"* ]] && [[ "$*" == *"comments"* ]]; then
    # comment post
    echo '{}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 1 ]
}

@test "applies state:blocked-untrusted-edit label on non-allowed edit" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[{"event":"body_edited","actor":{"login":"badactor"}}]'
else
    echo '{}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 1 ]
    # Should have called gh-state-label.sh set (which calls gh api POST labels)
    grep -qF "state:blocked-untrusted-edit" "$GH_CALLS"
}

@test "posts comment explaining the block on non-allowed edit" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[{"event":"body_edited","actor":{"login":"intruder"}}]'
else
    echo '{}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 1 ]
    # Should have called the comments endpoint
    grep -qF "comments" "$GH_CALLS"
}

@test "uses most recent body_edited event when multiple exist" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    # First edit by allowed user, second by non-allowed user
    echo '[{"event":"body_edited","actor":{"login":"wcjordan"}},{"event":"body_edited","actor":{"login":"badactor"}}]'
else
    echo '{}'
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo 42
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Error handling
# ---------------------------------------------------------------------------

@test "missing arguments: exits non-zero" {
    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" myrepo
    [ "$status" -ne 0 ]
}
