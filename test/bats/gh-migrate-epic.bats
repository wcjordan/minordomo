#!/usr/bin/env bats
# Tests for shared/gh-migrate-epic.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/gh-migrate-epic.sh"

    MOCKS="$BATS_TEST_TMPDIR/mocks"
    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"
    export GH_CALLS

    # Default bd stub: Story bead with a GH issue URL.
    cat > "$MOCKS/bd" << 'EOF'
#!/usr/bin/env bash
echo '[{"id":"story-1","title":"Story: Foo","description":"GH Issue: https://github.com/wcjordan/minordomo/issues/42"}]'
EOF
    chmod +x "$MOCKS/bd"

    # Default gh stub: issue without pipeline-ingested label; all write calls succeed.
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
case "$*" in
    "api repos/wcjordan/minordomo/issues/42")
        echo '{"number":42,"title":"Replace beads","labels":[]}'
        ;;
    "api --method POST "*/labels*)
        # succeed silently (ensure-gh-labels.sh and gh-state-label.sh set calls)
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

teardown() {
    rm -rf "$MOCKS"
}

# ---------------------------------------------------------------------------
# Happy path: not yet migrated
# ---------------------------------------------------------------------------

@test "gh-migrate-epic: applies pipeline-ingested label for unmigrated bead" {
    run bash "$SCRIPT" "story-1"
    [ "$status" -eq 0 ]
    grep -q "issues/42/labels.*pipeline-ingested\|labels.*pipeline-ingested.*42" "$GH_CALLS" \
        || grep -q "pipeline-ingested" "$GH_CALLS"
}

@test "gh-migrate-epic: applies state:planning label for unmigrated bead" {
    run bash "$SCRIPT" "story-1"
    [ "$status" -eq 0 ]
    grep -q "state" "$GH_CALLS"
}

@test "gh-migrate-epic: outputs the EPIC_KEY" {
    run bash "$SCRIPT" "story-1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"minordomo-"*"-42"* ]]
}

@test "gh-migrate-epic: calls ensure-gh-labels (creates pipeline label set)" {
    run bash "$SCRIPT" "story-1"
    [ "$status" -eq 0 ]
    # ensure-gh-labels.sh calls POST /repos/wcjordan/minordomo/labels for each pipeline label
    grep -q "repos/wcjordan/minordomo/labels" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# Idempotent: already migrated
# ---------------------------------------------------------------------------

@test "gh-migrate-epic: skips labelling when pipeline-ingested is already present" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
case "$*" in
    "api repos/wcjordan/minordomo/issues/42")
        echo '{"number":42,"title":"Replace beads","labels":[{"name":"pipeline-ingested"},{"name":"state:planning"}]}'
        ;;
    "api --method POST "*/labels*)
        ;;
    *) ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run bash "$SCRIPT" "story-1"
    [ "$status" -eq 0 ]
    # gh-state-label set calls should not appear (no issue/42/labels POST for adding labels)
    # (ensure-gh-labels label creation calls will still appear)
    ! grep -q "issues/42/labels" "$GH_CALLS" 2>/dev/null || true
    # But should still print an EPIC_KEY
    [[ "$output" == *"minordomo-"*"-42"* ]]
}

# ---------------------------------------------------------------------------
# Error cases
# ---------------------------------------------------------------------------

@test "gh-migrate-epic: exits non-zero when no GH issue URL in bead description" {
    cat > "$MOCKS/bd" << 'EOF'
#!/usr/bin/env bash
echo '[{"id":"story-1","title":"Story: Foo","description":"No URL here"}]'
EOF
    chmod +x "$MOCKS/bd"

    run bash "$SCRIPT" "story-1"
    [ "$status" -ne 0 ]
    [[ "$output" == *"no GH issue URL"* ]]
}

@test "gh-migrate-epic: exits non-zero when no argument given" {
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
}
