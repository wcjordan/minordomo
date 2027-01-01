#!/usr/bin/env bats
# Tests for shared/write-worker-exit-error.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    REPORT="$BATS_TEST_TMPDIR/report.txt"
    OUTPUT_FILE="$BATS_TEST_TMPDIR/claude-output.json"
    > "$REPORT"
    export EPIC_KEY="testrepo-testslug-1"
    export STAGE_NUM="3"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

get_error_field() {
    local field="$1"
    python3 -c "
import json, sys
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        d = json.loads(line)
        errs = d.get('errors', [])
        if errs:
            print(errs[0].get('$field', ''))
    except Exception:
        pass
" < "$REPORT"
}

get_field() {
    local field="$1"
    python3 -c "
import json, sys
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        d = json.loads(line)
        if '$field' in d:
            print(d['$field'])
    except Exception:
        pass
" < "$REPORT"
}

# ---------------------------------------------------------------------------
# Existing two-argument call (no claude output file)
# ---------------------------------------------------------------------------

@test "write-worker-exit-error: two-argument call writes claude_exit_nonzero error" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1"
    [ "$status" -eq 0 ]
    kind=$(get_error_field "kind")
    [ "$kind" = "claude_exit_nonzero" ]
}

@test "write-worker-exit-error: two-argument call message mentions exit code" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "2"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"2"* ]]
}

@test "write-worker-exit-error: two-argument call next defaults to sweep releases claim" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt=$(get_error_field "next")
    [ "$nxt" = "the sweep releases the claim after 12 hours" ]
}

@test "write-worker-exit-error: WORKER_EXIT_NEXT overrides the next text" {
    WORKER_EXIT_NEXT="retried on the next Majordomo run" \
        "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1"
    nxt=$(get_error_field "next")
    [ "$nxt" = "retried on the next Majordomo run" ]
}

# ---------------------------------------------------------------------------
# Third arg: claude output file with a result field
# ---------------------------------------------------------------------------

@test "write-worker-exit-error: result field from claude output is included in message" {
    cat > "$OUTPUT_FILE" << 'EOF'
{
  "type": "result",
  "result": "Usage limit reached: monthly quota exceeded",
  "is_error": true
}
EOF
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"Usage limit"* ]]
}

@test "write-worker-exit-error: result field is redacted through safe_message" {
    export JENKINS_API_KEY="supersecretkey12345"
    cat > "$OUTPUT_FILE" << EOF
{
  "type": "result",
  "result": "API error: invalid key supersecretkey12345",
  "is_error": true
}
EOF
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" != *"supersecretkey12345"* ]]
    unset JENKINS_API_KEY
}

# ---------------------------------------------------------------------------
# Exit code 137: process killed
# ---------------------------------------------------------------------------

@test "write-worker-exit-error: exit code 137 says process was killed" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "137"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"killed"* ]] || [[ "$msg" == *"137"* ]]
}

@test "write-worker-exit-error: exit code 137 with output file still says killed" {
    cat > "$OUTPUT_FILE" << 'EOF'
{
  "type": "result",
  "result": "some result text",
  "is_error": true
}
EOF
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "137" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"killed"* ]] || [[ "$msg" == *"137"* ]]
}

# ---------------------------------------------------------------------------
# Third arg: invalid or missing JSON
# ---------------------------------------------------------------------------

@test "write-worker-exit-error: invalid JSON in output file falls back to default message" {
    printf 'not valid json\n' > "$OUTPUT_FILE"
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    kind=$(get_error_field "kind")
    [ "$kind" = "claude_exit_nonzero" ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"1"* ]]
}

@test "write-worker-exit-error: missing output file falls back to default message" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "/nonexistent/output.json"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"1"* ]]
}

@test "write-worker-exit-error: empty output file falls back to default message" {
    > "$OUTPUT_FILE"
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"1"* ]]
}

@test "write-worker-exit-error: output file with no result field falls back to default message" {
    printf '{"type":"result","is_error":true}\n' > "$OUTPUT_FILE"
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1" "$OUTPUT_FILE"
    [ "$status" -eq 0 ]
    msg=$(get_error_field "message")
    [[ "$msg" == *"without a run log"* ]]
}

# ---------------------------------------------------------------------------
# General
# ---------------------------------------------------------------------------

@test "write-worker-exit-error: missing required arguments exits non-zero" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh"
    [ "$status" -ne 0 ]
}

@test "write-worker-exit-error: epic_key and stage_num are included in output" {
    run "$REPO_ROOT/shared/write-worker-exit-error.sh" "$REPORT" "1"
    [ "$status" -eq 0 ]
    epic=$(get_field "epic_key")
    stage=$(get_field "stage_num")
    [ "$epic" = "testrepo-testslug-1" ]
    [ "$stage" = "3" ]
}
