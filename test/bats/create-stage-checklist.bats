#!/usr/bin/env bats
# Tests for shared/create-stage-checklist.py

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/create-stage-checklist.py"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS

    PATCHED_BODY="$BATS_TEST_TMPDIR/patched-body.txt"
    export PATCHED_BODY

    SPEC_FILE="$BATS_TEST_TMPDIR/spec.md"
    cat > "$SPEC_FILE" << 'EOF'
# Plan

## Stage 1: First stage
### Description
Do the first thing.

## Stage 2: Second stage
### Description
Do the second thing.
EOF
    export SPEC_FILE

    _setup_gh_mock_no_checklist
}

teardown() {
    rm -rf "$MOCKS"
}

_setup_gh_mock_no_checklist() {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
if [[ "$*" == *"timeline"* ]]; then
    echo '[]'
elif [[ "$1" = "api" ]] && [[ "$*" != *"--method"* ]]; then
    echo '{"body": "Issue description."}'
elif [[ "$*" == *"--method PATCH"* ]]; then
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
    echo '{"body": "Issue description.\n\n---\n## Implementation Stages\n\n- [ ] Stage 1: First stage\n- [ ] Stage 2: Second stage"}'
elif [[ "$*" == *"--method PATCH"* ]]; then
    echo "$*" > "$PATCHED_BODY"
fi
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

@test "creates checklist from valid spec" {
    run python3 "$SCRIPT" myrepo 42 "$SPEC_FILE"
    [ "$status" -eq 0 ]
    grep -qF "PATCH" "$GH_CALLS"
}

@test "idempotent: no PATCH when checklist separator already present" {
    _setup_gh_mock_with_checklist
    run python3 "$SCRIPT" myrepo 42 "$SPEC_FILE"
    [ "$status" -eq 0 ]
    ! grep -qF "PATCH" "$GH_CALLS"
}

@test "exits non-zero when spec has no Stage headings" {
    echo "# No stages here" > "$BATS_TEST_TMPDIR/empty.md"
    run python3 "$SCRIPT" myrepo 42 "$BATS_TEST_TMPDIR/empty.md"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no '## Stage N: <title>' headings found"* ]]
}

@test "exits non-zero when spec has non-sequential stage numbers" {
    cat > "$BATS_TEST_TMPDIR/bad.md" << 'EOF'
## Stage 1: First
## Stage 3: Third
EOF
    run python3 "$SCRIPT" myrepo 42 "$BATS_TEST_TMPDIR/bad.md"
    [ "$status" -ne 0 ]
    [[ "$output" == *"expected Stage 2"* ]]
}

@test "exits non-zero when spec file does not exist" {
    run python3 "$SCRIPT" myrepo 42 /no/such/file.md
    [ "$status" -ne 0 ]
    [[ "$output" == *"spec file not found"* ]]
}

@test "exits non-zero when usage is wrong" {
    run python3 "$SCRIPT" myrepo 42
    [ "$status" -ne 0 ]
    [[ "$output" == *"Usage:"* ]]
}
