#!/usr/bin/env bats
# Tests for test/run-bats.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    FIXTURES="$BATS_TEST_TMPDIR/fixtures"
    export TMPDIR="$BATS_TEST_TMPDIR/tmp"
    mkdir -p "$FIXTURES" "$TMPDIR"
}

# Write a fixture file with one test.
# Usage: make_fixture <name> <test body>
make_fixture() {
    printf '@test "%s test" {\n    %s\n}\n' "$1" "$2" > "$FIXTURES/$1.bats"
}

# Run the script without the outer bats run's variables. Its internal directory also has to come
# off PATH: the "bats" there only works with variables that the real command sets (bats 1.13).
# Usage: run_script [VAR=value...]
run_script() {
    local var path unset_args=()
    for var in $(compgen -e BATS_); do
        unset_args+=(-u "$var")
    done
    path=":$PATH:"
    path="${path//":$BATS_LIBEXEC:"/:}"
    path="${path#:}"
    run env "${unset_args[@]}" PATH="${path%:}" "$@" bash "$REPO_ROOT/test/run-bats.sh" "$FIXTURES" 3>&-
}

@test "all files pass: exits 0 and prints each file and the totals" {
    make_fixture one true
    make_fixture two true
    printf '@test "extra test" {\n    true\n}\n' >> "$FIXTURES/two.bats"

    run_script
    [ "$status" -eq 0 ]
    [[ "$output" == *"PASS  one.bats (1 tests, "* ]]
    [[ "$output" == *"PASS  two.bats (2 tests, "* ]]
    [[ "$output" == *"Ran 2 files, 3 tests"* ]]
    [[ "$output" != *"Failed files:"* ]]
}

@test "one failing test: other files still run and the failure is at the end" {
    # BATS_JOBS=1 with the failing file largest, so it runs before the others.
    make_fixture bad 'echo "details of the failure"; false # padding to make this file the largest'
    make_fixture one true
    make_fixture two true

    run_script BATS_JOBS=1
    [ "$status" -ne 0 ]
    [[ "${lines[0]}" == *"FAIL  bad.bats"* ]]
    [[ "$output" == *"PASS  one.bats"*"PASS  two.bats"*"--- bad.bats ---"*"not ok 1 bad test"*"details of the failure"*"Ran 3 files, 3 tests"* ]] ||
        [[ "$output" == *"PASS  two.bats"*"PASS  one.bats"*"--- bad.bats ---"*"not ok 1 bad test"*"details of the failure"*"Ran 3 files, 3 tests"* ]]
    [ "${lines[${#lines[@]}-2]}" = "Failed files:" ]
    [ "${lines[${#lines[@]}-1]}" = "  bad.bats" ]
}

@test "syntax error in a file: exits non-zero and names the file" {
    make_fixture good true
    printf '@test "broken test" {\n    if true; then\n}\n' > "$FIXTURES/broken.bats"

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"PASS  good.bats"* ]]
    [[ "$output" == *"--- broken.bats ---"* ]]
    [ "${lines[${#lines[@]}-1]}" = "  broken.bats" ]
}

@test "killed process that leaves no result: exits non-zero and names the file" {
    make_fixture one true
    mkdir "$BATS_TEST_TMPDIR/mocks"
    printf '#!/bin/sh\nkill -9 $PPID\n' > "$BATS_TEST_TMPDIR/mocks/bats"
    chmod +x "$BATS_TEST_TMPDIR/mocks/bats"

    run_script PATH="$BATS_TEST_TMPDIR/mocks:$PATH"
    [ "$status" -ne 0 ]
    [ "${lines[${#lines[@]}-1]}" = "  one.bats (no result)" ]
}

@test "files run at the same time when BATS_JOBS allows it" {
    # Each test waits for the other one to start, so they only pass in parallel.
    local wait_for='for _ in $(seq 100); do [ -e "$SYNC/%s" ] && return 0; sleep 0.1; done; false'
    # shellcheck disable=SC2059
    make_fixture one "touch \"\$SYNC/one\"; $(printf "$wait_for" two)"
    # shellcheck disable=SC2059
    make_fixture two "touch \"\$SYNC/two\"; $(printf "$wait_for" one)"

    run_script BATS_JOBS=2 SYNC="$BATS_TEST_TMPDIR"
    [ "$status" -eq 0 ]
}

@test "empty directory: exits non-zero" {
    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"no .bats files in $FIXTURES"* ]]
}

@test "invalid BATS_JOBS: exits non-zero without running anything" {
    make_fixture one true
    for jobs in 0 -1 1.5 two; do
        run_script BATS_JOBS="$jobs"
        [ "$status" -ne 0 ]
        [[ "$output" == *"BATS_JOBS must be a positive whole number, got '$jobs'"* ]]
        [[ "$output" != *"one.bats"* ]]
    done
}

@test "temporary directory is removed on exit" {
    make_fixture bad false
    run_script
    [ "$status" -ne 0 ]
    [ -z "$(ls -A "$TMPDIR")" ]
}
