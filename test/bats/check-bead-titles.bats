#!/usr/bin/env bats
# Tests for shared/check-bead-titles.py

setup() {
    SHARED="$BATS_TEST_DIRNAME/../../shared"
    mkdir "$BATS_TEST_TMPDIR/mocks"
    cat > "$BATS_TEST_TMPDIR/mocks/bd" <<'MOCK'
#!/usr/bin/env bash
[ -z "${BD_FAIL:-}" ] || { echo "db locked" >&2; exit 1; }
[ "$*" = "list --all --limit 0 --json" ] || exit 1
echo "$BEADS"
MOCK
    chmod +x "$BATS_TEST_TMPDIR/mocks/bd"
    export PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
}

# beads <json objects>: the Story s, plus the given beads
beads() { export BEADS="[{\"id\": \"s\", \"title\": \"Story: X\", \"status\": \"open\", \"description\": \"GH Issue: u\"}, $1]"; }

# The job relies on check-run-errors.py detecting the failure from the appended output.
assert_bad() {
    run "$SHARED/check-bead-titles.py"
    [ "$status" -eq 1 ]
    [[ "$output" == *"$1"* ]]
    printf 'some agent output\n\n%s\n' "$output" > "$BATS_TEST_TMPDIR/log"
    run python3 "$SHARED/check-run-errors.py" "$BATS_TEST_TMPDIR/log"
    [ "$status" -eq 1 ]
}

@test "passes for correct titles, hand-filed beads and closed misnamed beads" {
    beads '{"id": "s.1", "title": "Plan: X", "status": "closed", "parent": "s"},
           {"id": "s.2", "title": "Stage 1: A", "status": "in_progress", "parent": "s"},
           {"id": "s.3", "title": "Stage 2: B", "status": "open", "parent": "s"},
           {"id": "s.4", "title": "Old", "status": "closed", "parent": "s"},
           {"id": "h", "title": "Hand-filed", "status": "open"}'
    run "$SHARED/check-bead-titles.py"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"errors": []'* ]]
}

@test "reports a stage without its prefix" {
    beads '{"id": "s.2", "title": "Roamer data format", "status": "open", "parent": "s"}'
    assert_bad "s.2: 'Roamer data format' is under Story s"
}

@test "reports a stage without a number" {
    beads '{"id": "s.2", "title": "Stage: A", "status": "open", "parent": "s"}'
    assert_bad "s.2: 'Stage: A' is under Story s"
}

@test "reports duplicate stage numbers" {
    beads '{"id": "s.2", "title": "Stage 1: A", "status": "closed", "parent": "s"},
           {"id": "s.3", "title": "Stage 1: B", "status": "open", "parent": "s"}'
    assert_bad "s.2, s.3: more than one Stage 1 under Story s"
}

@test "reports an ingested issue without the Story prefix" {
    beads '{"id": "t", "title": "Y", "status": "open", "description": "GH Issue: u"}'
    assert_bad "t: 'Y' tracks a GH issue"
}

@test "reports a failure to read beads" {
    export BD_FAIL=1
    assert_bad "could not check bead titles: db locked"
}
