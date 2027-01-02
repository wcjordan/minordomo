#!/usr/bin/env bats
# Tests for shared/majordomo.py: config validation, schedule check and usage check

load majordomo-helpers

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

@test "valid config with no new settings loads as before" {
    # Default CONFIG_FILE has no worker or worker_sessions keys — should load fine
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field load_config status)" == "ok" ]]
}

@test "invalid config: worker with bad value fails" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: badvalue
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_step_field load_config status)" == "error" ]]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
msg = next((s['message'] for s in d['steps'] if s['step'] == 'load_config'), '')
assert 'worker' in msg, f'expected worker in message: {msg}'
"
}

@test "invalid config: worker_sessions.stalled_hours not a positive number fails" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
worker_sessions:
  stalled_hours: -1
  max_attempts: 2
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_step_field load_config status)" == "error" ]]
}

@test "invalid config: worker_sessions.max_attempts zero fails" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
worker_sessions:
  stalled_hours: 3
  max_attempts: 0
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_step_field load_config status)" == "error" ]]
}

@test "valid config: worker_sessions with valid values loads ok" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
worker_sessions:
  stalled_hours: 3
  max_attempts: 2
EOF
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field load_config status)" == "ok" ]]
}

@test "valid config: worker: jenkins loads ok" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: jenkins
EOF
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field load_config status)" == "ok" ]]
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

    REQUEUE_RAN="$BATS_TEST_TMPDIR/requeue-ran"
    ADVANCE_RAN="$BATS_TEST_TMPDIR/advance-ran"
    cat > "$MOCKS/requeue-planning.sh" <<EOF
#!/usr/bin/env bash
touch "$REQUEUE_RAN"
exit 0
EOF
    cat > "$MOCKS/advance-finished-epics.sh" <<EOF
#!/usr/bin/env bash
touch "$ADVANCE_RAN"
exit 0
EOF
    chmod +x "$MOCKS/requeue-planning.sh" "$MOCKS/advance-finished-epics.sh"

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
    # requeue and advance both ran; poll_gh_issues and eval_planning_tasks did not
    [ -f "$REQUEUE_RAN" ]
    [ -f "$ADVANCE_RAN" ]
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

@test "over usage limit: requeue-planning.sh fails: exits 1, advance still ran, nothing ingested" {
    echo '{"chalk":{"issues":{"5":{"title":"New thing","labels":[],"state":"open"}},"labels":[],"pulls":[]}}' > "$GH_STATE"

    ADVANCE_RAN="$BATS_TEST_TMPDIR/advance-ran"
    cat > "$MOCKS/requeue-planning.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: requeue failed" >&2
exit 1
EOF
    cat > "$MOCKS/advance-finished-epics.sh" <<EOF
#!/usr/bin/env bash
touch "$ADVANCE_RAN"
exit 0
EOF
    chmod +x "$MOCKS/requeue-planning.sh" "$MOCKS/advance-finished-epics.sh"

    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"exit","reason":"usage_over_threshold"}))
sys.exit(1)
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [ -f "$ADVANCE_RAN" ]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' not in names, f'poll_gh_issues should not run: {names}'
"
    ! grep -qF "POST" "$GH_CALLS"
}

@test "over usage limit: advance-finished-epics.sh fails: exits 1, requeue still ran, nothing ingested" {
    echo '{"chalk":{"issues":{"5":{"title":"New thing","labels":[],"state":"open"}},"labels":[],"pulls":[]}}' > "$GH_STATE"

    REQUEUE_RAN="$BATS_TEST_TMPDIR/requeue-ran"
    cat > "$MOCKS/requeue-planning.sh" <<EOF
#!/usr/bin/env bash
touch "$REQUEUE_RAN"
exit 0
EOF
    cat > "$MOCKS/advance-finished-epics.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: advance failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/requeue-planning.sh" "$MOCKS/advance-finished-epics.sh"

    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"exit","reason":"usage_over_threshold"}))
sys.exit(1)
EOF
    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [ -f "$REQUEUE_RAN" ]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'poll_gh_issues' not in names, f'poll_gh_issues should not run: {names}'
"
    ! grep -qF "POST" "$GH_CALLS"
}
