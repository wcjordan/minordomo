#!/usr/bin/env bats
# Tests for shared/collect-stage-reports.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    REPORTS_DIR="$BATS_TEST_TMPDIR/reports"
    mkdir -p "$REPORTS_DIR"
    export STAGE_REPORTS_DIR="$REPORTS_DIR"
    OUTPUT="$BATS_TEST_TMPDIR/output.txt"

    # Stub notify-pr-discord.js to record calls without real HTTP
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"
    NOTIFY_CALLS="$BATS_TEST_TMPDIR/notify-calls.txt"
    export NOTIFY_CALLS

    cat > "$MOCKS/node" << 'STUB'
#!/usr/bin/env bash
# Record the file argument and exit 0
echo "$@" >> "$NOTIFY_CALLS"
exit 0
STUB
    chmod +x "$MOCKS/node"
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

@test "collect-stage-reports: no reports produces empty output file" {
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    [ -f "$OUTPUT" ]
    [ ! -s "$OUTPUT" ]
}

@test "collect-stage-reports: only a job error is collected without Discord notification" {
    printf '{"status":"failure","errors":[{"step":"setup_workspace","kind":"setup_failed"}]}\n' \
        > "$REPORTS_DIR/job-error.txt"
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    grep -q "setup_workspace" "$OUTPUT"
    # Discord not called for the job error
    [ ! -f "$NOTIFY_CALLS" ] || ! grep -q "job-error" "$NOTIFY_CALLS"
}

@test "collect-stage-reports: single stage report is included and Discord is notified" {
    printf '{"status":"success"}\n' > "$REPORTS_DIR/prompt-output-stage1.txt"
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    grep -q "success" "$OUTPUT"
    [ -f "$NOTIFY_CALLS" ]
    grep -q "prompt-output-stage1" "$NOTIFY_CALLS"
}

@test "collect-stage-reports: stage 10 appears after stage 9 in output" {
    printf 'content_stage_nine\n' > "$REPORTS_DIR/prompt-output-stage9.txt"
    printf 'content_stage_ten\n' > "$REPORTS_DIR/prompt-output-stage10.txt"
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    pos9=$(grep -n "content_stage_nine" "$OUTPUT" | cut -d: -f1)
    pos10=$(grep -n "content_stage_ten" "$OUTPUT" | cut -d: -f1)
    [ "$pos9" -lt "$pos10" ]
}

@test "collect-stage-reports: job error comes before stage reports" {
    printf 'job_error_content\n' > "$REPORTS_DIR/job-error.txt"
    printf 'stage_one_content\n' > "$REPORTS_DIR/prompt-output-stage1.txt"
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    pos_err=$(grep -n "job_error_content" "$OUTPUT" | cut -d: -f1)
    pos_stage=$(grep -n "stage_one_content" "$OUTPUT" | cut -d: -f1)
    [ "$pos_err" -lt "$pos_stage" ]
}

@test "collect-stage-reports: failed Discord notification does not fail the script" {
    printf '{"status":"success"}\n' > "$REPORTS_DIR/prompt-output-stage1.txt"
    # Override node mock to fail
    cat > "$MOCKS/node" << 'STUB'
#!/usr/bin/env bash
exit 1
STUB
    chmod +x "$MOCKS/node"
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    grep -q "success" "$OUTPUT"
}

@test "collect-stage-reports: multiple stage reports are all collected" {
    for s in 1 2 3; do
        printf 'stage_%s_data\n' "$s" > "$REPORTS_DIR/prompt-output-stage${s}.txt"
    done
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    grep -q "stage_1_data" "$OUTPUT"
    grep -q "stage_2_data" "$OUTPUT"
    grep -q "stage_3_data" "$OUTPUT"
}

@test "collect-stage-reports: Discord is called once per stage report" {
    for s in 1 2; do
        printf 'stage_%s\n' "$s" > "$REPORTS_DIR/prompt-output-stage${s}.txt"
    done
    run "$REPO_ROOT/shared/collect-stage-reports.sh" "$OUTPUT"
    [ "$status" -eq 0 ]
    [ -f "$NOTIFY_CALLS" ]
    call_count=$(wc -l < "$NOTIFY_CALLS")
    [ "$call_count" -eq 2 ]
}
