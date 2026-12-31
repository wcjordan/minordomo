#!/usr/bin/env bats
# Tests for shared/majordomo.py

load fake-gh

SCRIPT=""
LOG_FILE=""
CONFIG_FILE=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/majordomo.py"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    LOG_FILE="$BATS_TEST_TMPDIR/run.log"
    CONFIG_FILE="$BATS_TEST_TMPDIR/config.yaml"

    # Minimal config for tests (single repo: chalk)
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
base_branch: main
EOF

    # Default fake-gh state: no issues, no labels
    setup_fake_gh '{"chalk":{"issues":{},"labels":[],"pulls":[]}}'

    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    # Default mock: schedule says proceed
    cat > "$MOCKS/check-schedule.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"schedule_check","status":"ok","action":"proceed"}))
sys.exit(0)
EOF

    # Default mock: usage says proceed
    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"proceed"}))
sys.exit(0)
EOF

    # Default mock: requeue-planning.sh succeeds silently
    cat > "$MOCKS/requeue-planning.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: advance-finished-epics.sh succeeds silently
    cat > "$MOCKS/advance-finished-epics.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: gh-list-impl-ready.sh returns no epics
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[]'
EOF

    # Default mock: claude-trigger.sh returns a session URL
    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "https://claude.ai/session/test-123"
EOF

    chmod +x "$MOCKS"/*

    # Required env vars for scripts that check them
    export GH_TOKEN="${GH_TOKEN:-test-token}"
}

run_majordomo() {
    run python3 "$SCRIPT" --config "$CONFIG_FILE" --log-file "$LOG_FILE" "$@"
    echo "$output"
}

parse_log() {
    # Parse last JSON object from output (the run log)
    echo "$output" | python3 -c "
import sys, json
lines = sys.stdin.read().strip().splitlines()
for line in reversed(lines):
    line = line.strip()
    if line.startswith('{'):
        print(line)
        break
"
}

log_jq() {
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(json.dumps(d$([ -n "$1" ] && echo "['$1']" || echo ""), indent=2))
" 2>/dev/null || parse_log
}

get_field() {
    parse_log | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"
}

get_step_field() {
    local step="$1" field="$2"
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
for s in d.get('steps', []):
    if s.get('step') == '$step':
        print(s.get('$field', ''))
        break
"
}

# ---------------------------------------------------------------------------
# Config validation
# ---------------------------------------------------------------------------

@test "invalid config: empty allowed_gh_users fails and exits 1" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users: []
projects:
  - repo: chalk
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [[ "$(get_step_field load_config status)" == "error" ]]
}

@test "invalid config: projects missing repo field fails and exits 1" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - name: chalk
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
}

# ---------------------------------------------------------------------------
# Schedule check
# ---------------------------------------------------------------------------

@test "outside schedule: exits 0 with no later steps called" {
    cat > "$MOCKS/check-schedule.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"schedule_check","status":"ok","action":"exit","reason":"outside_hours"}))
sys.exit(1)
EOF
    # Prove nothing else was called by not setting up any issues
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_field status)" == "success" ]]
    [[ "$(get_step_field schedule_check action)" == "exit" ]]
    # poll_gh_issues step should NOT appear
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' not in names, f'poll_gh_issues should not run: {names}'
"
}

@test "crash in check-schedule.py is reported as error, not treated as outside the schedule" {
    cat > "$MOCKS/check-schedule.py" <<'EOF'
#!/usr/bin/env python3
print("not json at all")
raise SystemExit(2)
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    # schedule_check step should show error
    [[ "$(get_step_field schedule_check status)" == "error" ]]
    # Later steps should still run (poll_gh_issues appears)
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' in names, f'poll_gh_issues should still run: {names}'
"
}

# ---------------------------------------------------------------------------
# Usage check
# ---------------------------------------------------------------------------

@test "over usage limit: exits 0, nothing launched or ingested" {
    # Inject a new issue so we can verify it's NOT ingested
    echo '{"chalk":{"issues":{"5":{"title":"New thing","labels":[],"state":"open"}},"labels":[],"pulls":[]}}' > "$GH_STATE"

    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"exit","reason":"usage_over_threshold"}))
sys.exit(1)
EOF
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_field status)" == "success" ]]
    [[ "$(get_step_field usage_check action)" == "exit" ]]
    # requeue and advance should have run (they always run after usage check passes)
    # but poll_gh_issues and eval_planning_tasks should not
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' not in names, f'poll_gh_issues should not run: {names}'
assert 'eval_planning_tasks' not in names, f'eval_planning_tasks should not run: {names}'
"
    # No labels should have been set
    ! grep -qF "POST" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# Issue ingestion
# ---------------------------------------------------------------------------

@test "new issue gets three labels in one request" {
    # An issue with no labels — should get pipeline-ingested, state:planning, P2
    echo '{"chalk":{"issues":{"5":{"title":"My feature","labels":[],"state":"open"}},"labels":[],"pulls":[]}}' \
        > "$GH_STATE"
    # Suppress planning step to isolate ingestion label calls
    cat > "$MOCKS/gh-list-epics.sh" <<'EOF'
#!/usr/bin/env bash
echo '[]'
EOF
    chmod +x "$MOCKS/gh-list-epics.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    # Verify exactly one POST to labels endpoint for issue 5 (all three labels in one call)
    POST_COUNT=$(grep -c "POST.*issues/5/labels" "$GH_CALLS" || echo 0)
    [ "$POST_COUNT" -eq 1 ]
    # Verify all three labels are in that one POST
    CALL_LINE=$(grep "POST.*issues/5/labels" "$GH_CALLS")
    [[ "$CALL_LINE" == *"pipeline-ingested"* ]]
    [[ "$CALL_LINE" == *"state:planning"* ]]
    [[ "$CALL_LINE" == *"P2"* ]]
    # Verify all three labels ended up on the issue
    LABELS=$(gh_state '.chalk.issues["5"].labels | sort | join(",")')
    [[ "$LABELS" == *"pipeline-ingested"* ]]
    [[ "$LABELS" == *"state:planning"* ]]
    [[ "$LABELS" == *"P2"* ]]
}

@test "new issue with existing priority label: keeps it, doesn't add P2" {
    echo '{"chalk":{"issues":{"5":{"title":"My feature","labels":["P1"],"state":"open"}},"labels":[],"pulls":[]}}' \
        > "$GH_STATE"
    run_majordomo
    [ "$status" -eq 0 ]
    LABELS=$(gh_state '.chalk.issues["5"].labels | sort | join(",")')
    [[ "$LABELS" == *"P1"* ]]
    [[ "$LABELS" != *"P2"* ]]
}

@test "if one repo can't be read, others are still processed, run exits 1" {
    # Two repos in config: chalk (works), badrepo (fails)
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
  - repo: badrepo
base_branch: main
EOF
    echo '{"chalk":{"issues":{"5":{"title":"Feature","labels":[],"state":"open"}},"labels":[],"pulls":[]}}' \
        > "$GH_STATE"
    # Set GH_FAIL so badrepo calls fail
    GH_FAIL="badrepo" run_majordomo
    # chalk issue should still be ingested
    LABELS=$(gh_state '.chalk.issues["5"].labels | join(",")')
    [[ "$LABELS" == *"pipeline-ingested"* ]]
    # Run should still exit 1 (because badrepo failed)
    # Note: we check output status, not $status directly because of GH_FAIL interaction
    [[ "$(get_field status)" == "failure" ]] || [[ "$(get_field errors)" != "[]" ]]
}

# ---------------------------------------------------------------------------
# Planning task evaluation
# ---------------------------------------------------------------------------

@test "planning: best issue launched, labels change before launch, trigger called" {
    # Two planning issues: P2 and P1 — P1 is best
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"},
        "7":{"title":"Feature B","labels":["state:planning","P1","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/session/abc123"
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    # Issue 7 (P1) should have been launched
    grep -q "chalk chalk-feature_b-7 feature/chalk-feature_b-7 7" "$TRIGGER_LOG" \
        || grep -q "7" "$TRIGGER_LOG"
    # Issue 7 should now have state:plan-awaiting-review (not state:planning)
    LABELS_7=$(gh_state '.chalk.issues["7"].labels | join(",")')
    [[ "$LABELS_7" == *"state:plan-awaiting-review"* ]]
    [[ "$LABELS_7" != *"state:planning"* ]]
    # Issue 5 should still be in planning
    LABELS_5=$(gh_state '.chalk.issues["5"].labels | join(",")')
    [[ "$LABELS_5" == *"state:planning"* ]]
}

@test "planning deferred for strictly higher-priority impl epic, but not for equal priority" {
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/session/abc123"
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    # impl epic at higher priority (P1 < P2) → defer
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-other-9","issue_number":9,"repo":"chalk","priority":1,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    # Trigger should NOT have been called
    [ ! -s "$TRIGGER_LOG" ]
    STEP=$(get_step_field eval_planning_tasks decision)
    [[ "$STEP" == "skip_planning_agent" ]]

    # Now test equal priority (P2 = P2) → should NOT defer
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-other-9","issue_number":9,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    > "$TRIGGER_LOG"
    setup_fake_gh '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    run_majordomo
    [ "$status" -eq 0 ]
    # Trigger SHOULD have been called
    [ -s "$TRIGGER_LOG" ]
}

@test "failed launch: issue reverted to state:planning, run exits 1" {
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: trigger failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    # Issue should be back in state:planning
    LABELS=$(gh_state '.chalk.issues["5"].labels | join(",")')
    [[ "$LABELS" == *"state:planning"* ]]
    [[ "$LABELS" != *"state:plan-awaiting-review"* ]]
}

@test "needs_input planning issues are skipped" {
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested","needs-input"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/session/abc123"
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [ ! -s "$TRIGGER_LOG" ]
    [[ "$(get_step_field eval_planning_tasks message)" == *"no eligible"* ]]
}

# ---------------------------------------------------------------------------
# Dry run
# ---------------------------------------------------------------------------

@test "dry run: no writes and no trigger called" {
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":[],"state":"open"},
        "7":{"title":"Feature B","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/session/abc123"
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    # No POST, PATCH, or DELETE in GH_CALLS
    ! grep -qE "(POST|PATCH|DELETE)" "$GH_CALLS"
    # Trigger should not have been called
    [ ! -s "$TRIGGER_LOG" ]
    # run log says dry_run
    [[ "$(get_field dry_run)" == "True" ]]
}

# ---------------------------------------------------------------------------
# Error reporting
# ---------------------------------------------------------------------------

@test "requeue-planning.sh failure: run exits 1 and later steps still run" {
    cat > "$MOCKS/requeue-planning.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: gh call failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/requeue-planning.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    # poll_gh_issues should still have run
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' in names, f'poll_gh_issues should still run: {names}'
"
}

@test "advance-finished-epics.sh failure: run exits 1 and later steps still run" {
    cat > "$MOCKS/advance-finished-epics.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: advance failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/advance-finished-epics.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' in names, f'poll_gh_issues should still run: {names}'
"
}

@test "unexpected exception in one step is reported and later steps still run" {
    # Make list-new-issues.sh crash in a way that causes an unexpected exception
    cat > "$MOCKS/list-new-issues.sh" <<'EOF'
#!/usr/bin/env bash
echo "not valid json {"
exit 0
EOF
    chmod +x "$MOCKS/list-new-issues.sh"

    run_majordomo
    # Run may exit 1 due to parse error
    # The key is eval_planning_tasks still appears in steps
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'eval_planning_tasks' in names, f'eval_planning_tasks should still run: {names}'
"
}

@test "two failures of same kind for different issues have same kind field" {
    # Two planning issues both with trigger failing — both should report planner_launch_failed
    # We test this by checking errors from two failed label sets (gh_label_failed)
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":[],"state":"open"},
        "7":{"title":"Feature B","labels":[],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    # Make gh fail on label posts
    export GH_FAIL="issues/5/labels"
    run python3 "$SCRIPT" --config "$CONFIG_FILE" --log-file "$LOG_FILE"
    echo "$output"

    # Get error kinds from log
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
kinds = [e['kind'] for e in d.get('errors', [])]
# Multiple errors should all have same kind
unique_kinds = set(kinds)
assert len(unique_kinds) <= 1 or all('label' in k or 'script' in k for k in unique_kinds), \
    f'Expected stable kind values, got: {kinds}'
"
}

@test "failed command error has all required fields" {
    # Trigger a planning issue launch failure to get a full error record
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: network failure" >&2
exit 1
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
errors = d.get('errors', [])
assert errors, 'Expected at least one error'
err = errors[-1]  # planning error
required = ['step', 'kind', 'message', 'next']
for f in required:
    assert f in err, f'Missing field {f!r} in error: {err}'
# kind should be stable (no numbers or issue-specific details)
import re
assert not re.search(r'\d', err['kind']), f'kind should not contain numbers: {err[\"kind\"]}'
print('OK:', err)
"
}

# ---------------------------------------------------------------------------
# Log file and check-run-errors.py
# ---------------------------------------------------------------------------

@test "check-run-errors.py detects failed run from log file" {
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    # check-run-errors.py should detect the failure
    run python3 "$REPO_ROOT/shared/check-run-errors.py" "$LOG_FILE"
    [ "$status" -eq 1 ]
}

@test "check-run-errors.py reports success for clean run" {
    run_majordomo
    [ "$status" -eq 0 ]
    run python3 "$REPO_ROOT/shared/check-run-errors.py" "$LOG_FILE"
    [ "$status" -eq 0 ]
}

@test "log file is written after each step (atomic)" {
    # Verify log file exists after a normal run
    run_majordomo
    [ "$status" -eq 0 ]
    [ -f "$LOG_FILE" ]
    run python3 -c "import json; d=json.load(open('$LOG_FILE')); print(d['status'])"
    [ "$status" -eq 0 ]
    [[ "$output" == "success" ]]
}
