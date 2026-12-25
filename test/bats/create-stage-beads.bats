#!/usr/bin/env bats
# Tests for shared/create-stage-beads.py
bats_require_minimum_version 1.5.0

setup() {
    SCRIPT="$BATS_TEST_DIRNAME/../../shared/create-stage-beads.py"
    SPEC="$BATS_TEST_TMPDIR/spec.md"
    export CALLS="$BATS_TEST_TMPDIR/calls.log" EXISTING='[]'
    : > "$CALLS"
    mkdir "$BATS_TEST_TMPDIR/mocks"
    cat > "$BATS_TEST_TMPDIR/mocks/bd" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
    list) echo "$EXISTING" ;;
    create)
        echo "$*" >> "$CALLS"
        n=$(grep -c '^create' "$CALLS")
        [ "$n" != "${FAIL_CREATE:-}" ] || exit 1
        echo "{\"id\": \"new-$n\"}" ;;
    dep) echo "$*" >> "$CALLS" ;;
    dolt) echo "dolt noise" ;;
esac
MOCK
    chmod +x "$BATS_TEST_TMPDIR/mocks/bd"
    export PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
    printf '# Spec\n\n## Stage 1: First thing\ntext\n\n## Stage 2: Second: `x`\n\n## Notes\n' > "$SPEC"
}

@test "creates prefixed, chained stages and prints their IDs" {
    run --separate-stderr "$SCRIPT" s-1 "$SPEC" 1
    [ "$status" -eq 0 ]
    [ "$output" = $'new-1\nnew-2' ]
    [ "$(cat "$CALLS")" = 'create Stage 1: First thing --parent s-1 --priority 1 --json
create Stage 2: Second: `x` --parent s-1 --priority 1 --json
dep add new-2 new-1' ]
}

@test "reuses stages that already exist" {
    export EXISTING='[{"id": "old", "title": "Stage 1: First thing"}, {"id": "p", "title": "Plan: X"}]'
    run --separate-stderr "$SCRIPT" s-1 "$SPEC" 2
    [ "$status" -eq 0 ]
    [ "$output" = $'old\nnew-1' ]
    [ "$(grep -c '^create' "$CALLS")" -eq 1 ]
    grep -qx "dep add new-1 old" "$CALLS"
}

@test "ignores headings inside code fences" {
    printf '```\n## Stage 1: Example\n```\n## Stage 1: Real\n' > "$SPEC"
    run --separate-stderr "$SCRIPT" s-1 "$SPEC" 2
    [ "$status" -eq 0 ]
    grep -q "^create Stage 1: Real " "$CALLS"
    [ "$(grep -c '^create' "$CALLS")" -eq 1 ]
}

@test "creates nothing when the stages can't be parsed" {
    for body in '# no stages' '## Stage 1 - dash' '## Stage 1:' '## Stage 2: skips one' \
                $'## Stage 1: a\n## Stage 1: b'; do
        echo "$body" > "$SPEC"
        run --separate-stderr "$SCRIPT" s-1 "$SPEC" 2
        [ "$status" -eq 1 ]
        [[ "$stderr" == "create-stage-beads: s-1: "* ]]
    done
    [ ! -s "$CALLS" ]
}

@test "exits 1 when a create fails" {
    export FAIL_CREATE=2
    run --separate-stderr "$SCRIPT" s-1 "$SPEC" 2
    [ "$status" -eq 1 ]
    [ "$output" = "new-1" ]
}
