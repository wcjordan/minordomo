#!/usr/bin/env bats
# Tests for shared/check-run-errors.py

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    SCRIPT="$REPO_ROOT/shared/check-run-errors.py"
    SUCCESS_FIXTURE="$REPO_ROOT/test/fixtures/prompt-output-success.txt"
    ERRORS_FIXTURE="$REPO_ROOT/test/fixtures/prompt-output-errors.txt"
    export SCRIPT SUCCESS_FIXTURE ERRORS_FIXTURE
}

# --- Multi-line markdown JSON format (real Jenkins build output) ---

@test "exits 0 for run log with no errors (build-81 style)" {
    run python3 "$SCRIPT" "$SUCCESS_FIXTURE"
    [ "$status" -eq 0 ]
}

@test "exits 1 for run log with non-empty errors array (build-56 style)" {
    run python3 "$SCRIPT" "$ERRORS_FIXTURE"
    [ "$status" -eq 1 ]
}

# --- Compact single-line JSON format (claude-output-*.json result field format) ---

@test "exits 1 for inline JSON with status failure" {
    run python3 "$REPO_ROOT/shared/report-token-usage.py" \
        "$REPO_ROOT/test/fixtures/claude-output-error.json"
    INLINE_OUTPUT="$output"
    TMPFILE="$(mktemp)"
    echo "$INLINE_OUTPUT" > "$TMPFILE"
    run python3 "$SCRIPT" "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 1 ]
}

@test "exits 0 for inline JSON with status success and empty errors" {
    run python3 "$REPO_ROOT/shared/report-token-usage.py" \
        "$REPO_ROOT/test/fixtures/claude-output-success.json"
    INLINE_OUTPUT="$output"
    TMPFILE="$(mktemp)"
    echo "$INLINE_OUTPUT" > "$TMPFILE"
    run python3 "$SCRIPT" "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
}

# --- Edge cases ---

@test "exits 0 when file does not exist" {
    run python3 "$SCRIPT" "/nonexistent/path/to/prompt-output.txt"
    [ "$status" -eq 0 ]
}

@test "exits 0 when file has no JSON" {
    TMPFILE="$(mktemp)"
    echo "=== Token Usage ===" > "$TMPFILE"
    echo "  Input tokens: 1,234" >> "$TMPFILE"
    run python3 "$SCRIPT" "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
}

@test "exits 1 when an earlier stage's inline run log has errors but the last succeeds" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '=== Agent Output ===' \
        '{"status": "failure", "steps": [], "errors": ["stage 1 broke"]}' \
        '' \
        '=== Agent Output ===' \
        '{"status": "success", "steps": [], "errors": []}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 1 ]
}

# --- --transcript flag (Claude Code JSONL transcript mode) ---

@test "--transcript: exits 0 for success transcript fixture" {
    run python3 "$SCRIPT" --transcript "$REPO_ROOT/test/fixtures/claude-transcript-success.jsonl"
    [ "$status" -eq 0 ]
}

@test "--transcript: exits 1 when assistant text contains failure status" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"go"}]}}' \
        '{"type":"assistant","message":{"content":[{"type":"text","text":"```json\n{\"status\": \"failure\", \"errors\": [\"something broke\"]}\n```"}],"usage":{"input_tokens":1,"output_tokens":1,"cache_read_input_tokens":0}}}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --transcript "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 1 ]
}

@test "--transcript: ignores non-assistant entries when scanning for errors" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"type":"user","message":{"role":"user","content":[{"type":"text","text":"```json\n{\"status\":\"failure\",\"errors\":[\"x\"]}\n```"}]}}' \
        '{"type":"assistant","message":{"content":[{"type":"text","text":"all good"}],"usage":{"input_tokens":1,"output_tokens":1,"cache_read_input_tokens":0}}}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --transcript "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
}

@test "--transcript: accepts an extra positional arg (ignored in transcript mode)" {
    run python3 "$SCRIPT" --transcript "$REPO_ROOT/test/fixtures/claude-transcript-success.jsonl" /tmp/prompt-output.txt
    [ "$status" -eq 0 ]
}

@test "--transcript: exits 0 when transcript does not exist" {
    run python3 "$SCRIPT" --transcript "/nonexistent/transcript.jsonl"
    [ "$status" -eq 0 ]
}

# --- --worker-failure flag ---

@test "--worker-failure: failed tests step gives worker_tests/worker_failed" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"status":"failure","steps":[{"step":"tests","status":"error","message":"make test exited 2: ..."}],"errors":["tests failed"]}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --worker-failure "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['step'] == 'worker_tests', repr(d)
assert d['kind'] == 'worker_failed', repr(d)
"
}

@test "--worker-failure: needs_input at top level gives needs_input kind" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"status":"failure","kind":"needs_input","steps":[{"step":"implement","status":"error","message":"blocked"}],"errors":[]}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --worker-failure "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['kind'] == 'needs_input', repr(d)
assert d['step'] == 'worker_implement', repr(d)
"
}

@test "--worker-failure: needs_input in errors array gives needs_input kind" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"status":"failure","steps":[{"step":"commit","status":"error","message":"x"}],"errors":[{"kind":"needs_input","step":"commit"}]}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --worker-failure "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['kind'] == 'needs_input', repr(d)
"
}

@test "--worker-failure: unknown step name gives worker_unknown" {
    TMPFILE="$(mktemp)"
    printf '%s\n' \
        '{"status":"failure","steps":[{"step":"some_internal_step","status":"error","message":"x"}],"errors":["x"]}' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --worker-failure "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['step'] == 'worker_unknown', repr(d)
assert d['kind'] == 'worker_failed', repr(d)
"
}

@test "--worker-failure: missing file gives worker_unknown/worker_failed" {
    run python3 "$SCRIPT" --worker-failure "/nonexistent/report.txt"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['step'] == 'worker_unknown', repr(d)
assert d['kind'] == 'worker_failed', repr(d)
"
}

@test "--worker-failure: run log in markdown code block is classified" {
    TMPFILE="$(mktemp)"
    printf '=== Agent Output ===\n```json\n{"status":"failure","steps":[{"step":"read_spec","status":"error","message":"missing"}],"errors":["missing"]}\n```\n' \
        > "$TMPFILE"
    run python3 "$SCRIPT" --worker-failure "$TMPFILE"
    rm -f "$TMPFILE"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json,sys; d=json.load(sys.stdin)
assert d['step'] == 'worker_read_spec', repr(d)
assert d['kind'] == 'worker_failed', repr(d)
"
}
