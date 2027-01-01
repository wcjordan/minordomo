#!/usr/bin/env bats
# Tests for shared/write-job-error.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    REPORT="$BATS_TEST_TMPDIR/report.txt"
    MSG_FILE="$BATS_TEST_TMPDIR/msg.txt"
    > "$REPORT"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

parse_error() {
    python3 -c "
import json, sys
line = sys.stdin.read().strip()
d = json.loads(line)
errs = d.get('errors', [])
e = errs[0] if errs else {}
print(e.get('$1', ''))
"
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

@test "write-job-error: normal output appends one-line JSON with step and kind" {
    printf 'something went wrong\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    lines_written=$(wc -l < "$REPORT")
    [ "$lines_written" -eq 1 ]
    line=$(cat "$REPORT")
    step=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['step'])")
    kind=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['kind'])")
    [ "$step" = "setup_workspace" ]
    [ "$kind" = "setup_failed" ]
}

@test "write-job-error: message from file appears in output" {
    printf 'bootstrap clone failed at line 42\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    msg=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['message'])")
    [[ "$msg" == *"bootstrap clone failed"* ]]
}

@test "write-job-error: missing message file produces generic message" {
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "/nonexistent/path.txt"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    msg=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['message'])")
    [ "$msg" = "setup_workspace failed" ]
}

@test "write-job-error: empty message file produces generic message" {
    > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "read_checklist" "no_stages" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    msg=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['message'])")
    [ "$msg" = "read_checklist failed" ]
}

@test "write-job-error: quotes and newlines in message do not break JSON" {
    printf 'line one\nline "two" here\nline three\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    # Must be valid single-line JSON
    python3 -c "import json, sys; json.loads(sys.stdin.read())" < "$REPORT"
}

@test "write-job-error: token in output is redacted" {
    # GH_TOKEN gets redacted by safe_message / redact
    export GH_TOKEN="ghp_testtoken1234567890abcde"
    printf 'fatal: auth failed with token %s\n' "$GH_TOKEN" > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    [[ "$line" != *"$GH_TOKEN"* ]]
    [[ "$line" == *"[redacted]"* ]]
    unset GH_TOKEN
}

@test "write-job-error: retried is false in the error entry" {
    printf 'failure\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    retried=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['retried'])")
    [ "$retried" = "False" ]
}

@test "write-job-error: status is failure" {
    printf 'failure\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    st=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['status'])")
    [ "$st" = "failure" ]
}

@test "write-job-error: missing arguments exits non-zero" {
    run "$REPO_ROOT/shared/write-job-error.sh"
    [ "$status" -ne 0 ]
}

@test "write-job-error: appends to existing report file" {
    printf 'existing content\n' > "$REPORT"
    printf 'error\n' > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    first_line=$(head -1 "$REPORT")
    [ "$first_line" = "existing content" ]
    lines_written=$(wc -l < "$REPORT")
    [ "$lines_written" -eq 2 ]
}

@test "write-job-error: only last 10 non-empty lines are used from message file" {
    # Write 15 non-empty lines; last 10 are lines 6-15
    for i in $(seq 1 15); do printf 'uniqueprefix_%s_line\n' "$i"; done > "$MSG_FILE"
    run "$REPO_ROOT/shared/write-job-error.sh" "$REPORT" "setup_workspace" "setup_failed" "$MSG_FILE"
    [ "$status" -eq 0 ]
    line=$(cat "$REPORT")
    msg=$(echo "$line" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['errors'][0]['message'])")
    # Line 15 (last) must appear
    [[ "$msg" == *"uniqueprefix_15_line"* ]]
    # Line 5 (outside the 10-line window) must not appear
    [[ "$msg" != *"uniqueprefix_5_line"* ]]
}
