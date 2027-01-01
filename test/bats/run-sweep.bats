#!/usr/bin/env bats
# Tests for shared/run-sweep.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT

    # run-sweep.sh calls scripts via SCRIPT_DIR (derived from BASH_SOURCE[0]).
    # Copy it to a temp dir and place mocks alongside it so SCRIPT_DIR points there.
    FAKE_SHARED="$BATS_TEST_TMPDIR/fake-shared"
    mkdir -p "$FAKE_SHARED"
    cp "$REPO_ROOT/shared/run-sweep.sh" "$FAKE_SHARED/run-sweep.sh"
    SCRIPT="$FAKE_SHARED/run-sweep.sh"
    export SCRIPT FAKE_SHARED

    export BASE_BRANCH="main"
    export SWEEP_LOG_FILE="$BATS_TEST_TMPDIR/sweep-run.log"
    export CALLS="$BATS_TEST_TMPDIR/calls.txt"
    : > "$CALLS"

    # Default sweep-stale-tasks.sh: succeeds
    cat > "$FAKE_SHARED/sweep-stale-tasks.sh" << MOCK
#!/usr/bin/env bash
echo "stale" >> "\$CALLS"
exit 0
MOCK
    chmod +x "$FAKE_SHARED/sweep-stale-tasks.sh"

    # Default file-failure-issues.py: succeeds and writes a log
    cat > "$FAKE_SHARED/file-failure-issues.py" << MOCK
#!/usr/bin/env python3
import json, sys, os
log = os.environ.get('SWEEP_LOG_FILE', '/tmp/sweep-run.log')
with open(log, 'w') as f:
    json.dump({"status": "success", "args": sys.argv[1:]}, f)
calls = os.environ.get('CALLS', '/tmp/calls.txt')
with open(calls, 'a') as f:
    f.write('filer ' + ' '.join(sys.argv[1:]) + '\n')
sys.exit(0)
MOCK
    chmod +x "$FAKE_SHARED/file-failure-issues.py"

    # Default update-heartbeat.sh: succeeds
    cat > "$FAKE_SHARED/update-heartbeat.sh" << MOCK
#!/usr/bin/env bash
echo "heartbeat" >> "\$CALLS"
exit 0
MOCK
    chmod +x "$FAKE_SHARED/update-heartbeat.sh"

    # Default write-job-error.sh: delegates to real implementation
    # failure_report.py must be alongside write-job-error.sh since it imports from SCRIPT_DIR
    cp "$REPO_ROOT/shared/write-job-error.sh" "$FAKE_SHARED/write-job-error.sh"
    cp "$REPO_ROOT/shared/failure_report.py" "$FAKE_SHARED/failure_report.py"
}

@test "on base branch: runs both scripts and succeeds" {
    export BRANCH_NAME="main"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "^stale$" "$CALLS"
    grep -q "^filer " "$CALLS"
    ! grep -q "\-\-dry-run" "$CALLS"
}

@test "on base branch: filer is called without --dry-run" {
    export BRANCH_NAME="main"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "^filer --log-file" "$CALLS"
    ! grep -q "\-\-dry-run" "$CALLS"
}

@test "on feature branch: skips stale sweep and passes --dry-run to filer" {
    export BRANCH_NAME="feature/my-epic"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    ! grep -q "^stale$" "$CALLS"
    grep -q "^filer --dry-run" "$CALLS"
}

@test "if sweep-stale-tasks fails, filer still runs and job exits non-zero" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/sweep-stale-tasks.sh" << 'MOCK'
#!/usr/bin/env bash
echo "stale" >> "$CALLS"
exit 1
MOCK
    chmod +x "$FAKE_SHARED/sweep-stale-tasks.sh"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    grep -q "^stale$" "$CALLS"
    grep -q "^filer " "$CALLS"
}

@test "if filer fails, job exits non-zero" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/file-failure-issues.py" << MOCK
#!/usr/bin/env python3
import sys, os
calls = os.environ.get('CALLS', '/tmp/calls.txt')
with open(calls, 'a') as f:
    f.write('filer ' + ' '.join(sys.argv[1:]) + '\n')
sys.exit(1)
MOCK
    chmod +x "$FAKE_SHARED/file-failure-issues.py"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    grep -q "^filer " "$CALLS"
}

@test "log file path is passed to filer" {
    export BRANCH_NAME="main"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "sweep-run.log" "$CALLS"
}

@test "on base branch: heartbeat is updated after filing" {
    export BRANCH_NAME="main"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "^heartbeat$" "$CALLS"
}

@test "on feature branch: heartbeat is not updated" {
    export BRANCH_NAME="feature/my-epic"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    ! grep -q "^heartbeat$" "$CALLS"
}

@test "heartbeat runs even when sweep-stale-tasks fails" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/sweep-stale-tasks.sh" << 'MOCK'
#!/usr/bin/env bash
echo "stale" >> "$CALLS"
exit 1
MOCK
    chmod +x "$FAKE_SHARED/sweep-stale-tasks.sh"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    grep -q "^heartbeat$" "$CALLS"
}

@test "heartbeat runs even when filer fails" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/file-failure-issues.py" << MOCK
#!/usr/bin/env python3
import sys, os
calls = os.environ.get('CALLS', '/tmp/calls.txt')
with open(calls, 'a') as f:
    f.write('filer ' + ' '.join(sys.argv[1:]) + '\n')
sys.exit(1)
MOCK
    chmod +x "$FAKE_SHARED/file-failure-issues.py"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    grep -q "^heartbeat$" "$CALLS"
}

@test "if heartbeat fails, job exits non-zero" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/update-heartbeat.sh" << 'MOCK'
#!/usr/bin/env bash
echo "heartbeat" >> "$CALLS"
exit 1
MOCK
    chmod +x "$FAKE_SHARED/update-heartbeat.sh"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    grep -q "^heartbeat$" "$CALLS"
}

@test "old log file is removed before run" {
    export BRANCH_NAME="main"
    printf 'stale content\n' > "$SWEEP_LOG_FILE"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    ! grep -q "stale content" "$SWEEP_LOG_FILE"
}

@test "successful sweep log has no extra structured error entries" {
    export BRANCH_NAME="main"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    ! grep -q '"stale_sweep"' "$SWEEP_LOG_FILE"
    ! grep -q '"heartbeat"' "$SWEEP_LOG_FILE"
    ! grep -q '"file_issues"' "$SWEEP_LOG_FILE"
}

@test "stale sweep failure appends stale_sweep/script_failed to log" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/sweep-stale-tasks.sh" << 'MOCK'
#!/usr/bin/env bash
echo "stale" >> "$CALLS"
echo "stale task error" >&2
exit 1
MOCK
    chmod +x "$FAKE_SHARED/sweep-stale-tasks.sh"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    [ -s "$SWEEP_LOG_FILE" ]
    grep -q '"stale_sweep"' "$SWEEP_LOG_FILE"
    grep -q '"script_failed"' "$SWEEP_LOG_FILE"
}

@test "heartbeat failure appends heartbeat/script_failed to log" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/update-heartbeat.sh" << 'MOCK'
#!/usr/bin/env bash
echo "heartbeat" >> "$CALLS"
echo "heartbeat error" >&2
exit 1
MOCK
    chmod +x "$FAKE_SHARED/update-heartbeat.sh"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    [ -s "$SWEEP_LOG_FILE" ]
    grep -q '"heartbeat"' "$SWEEP_LOG_FILE"
    grep -q '"script_failed"' "$SWEEP_LOG_FILE"
}

@test "filer fails without writing log: log gets file_issues/script_failed entry" {
    export BRANCH_NAME="main"
    cat > "$FAKE_SHARED/file-failure-issues.py" << MOCK
#!/usr/bin/env python3
import sys, os
calls = os.environ.get('CALLS', '/tmp/calls.txt')
with open(calls, 'a') as f:
    f.write('filer ' + ' '.join(sys.argv[1:]) + '\n')
import sys
print("filer crashed", file=sys.stderr)
sys.exit(1)
MOCK
    chmod +x "$FAKE_SHARED/file-failure-issues.py"

    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    [ -s "$SWEEP_LOG_FILE" ]
    grep -q '"file_issues"' "$SWEEP_LOG_FILE"
    grep -q '"script_failed"' "$SWEEP_LOG_FILE"
}
