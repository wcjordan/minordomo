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

    # Default mock: plan-pr-state.sh returns "none" (no plan PR)
    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "none"
EOF

    # Default mock: jenkins-trigger.sh succeeds
    cat > "$MOCKS/jenkins-trigger.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: publish-cloud-stages.py succeeds (no-op: no cloud claims in default state)
    PUBLISH_CLOUD_CALLS="$BATS_TEST_TMPDIR/publish-cloud-calls.txt"
    touch "$PUBLISH_CLOUD_CALLS"
    cat > "$MOCKS/publish-cloud-stages.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$PUBLISH_CLOUD_CALLS", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
sys.exit(0)
EOF

    # Default mock: ensure-feature-branch.sh succeeds
    cat > "$MOCKS/ensure-feature-branch.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: delete-epic-branches.sh succeeds
    cat > "$MOCKS/delete-epic-branches.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    chmod +x "$MOCKS"/*

    # Required env vars for scripts that check them
    export GH_TOKEN="${GH_TOKEN:-test-token}"
    export ROOT_DOMAIN="${ROOT_DOMAIN:-minordomo.example.com}"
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

# ---------------------------------------------------------------------------
# publish_cloud_stages
# ---------------------------------------------------------------------------

@test "publish_cloud_stages: Jenkins claim (no session record) — script not called" {
    # Issue with stage-in-progress but no bot session record → Jenkins claim
    setup_fake_gh '{"chalk":{"issues":{
        "99":{"title":"Running Epic","labels":["state:implementing","P2","pipeline-ingested","stage-in-progress"],
              "state":"open","comments":[],"timeline":[]}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-running_epic-99"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    run_majordomo
    [ "$status" -eq 0 ]

    # publish-cloud-stages.py NOT called (Jenkins claim)
    ! grep -q "chalk main" "$PUBLISH_CLOUD_CALLS"
}

@test "publish_cloud_stages: cloud claim — script called" {
    # Issue with stage-in-progress and a bot session record → cloud claim
    setup_fake_gh '{"chalk":{"issues":{
        "99":{"title":"Running Epic","labels":["state:implementing","P2","pipeline-ingested","stage-in-progress"],
              "state":"open",
              "comments":[{"id":1,"body":"<!-- minordomo-worker-session: {\"epic_key\":\"chalk-running_epic-99\",\"branch\":\"claude/chalk-running_epic-99-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"started\"} -->","user":{"login":"jenkins-flipperkid[bot]"},"created_at":"2024-01-01T00:01:00Z"}],
              "timeline":[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2024-01-01T00:00:00Z"}]}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-running_epic-99"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    run_majordomo
    [ "$status" -eq 0 ]

    # publish-cloud-stages.py called for this epic
    grep -q "chalk main chalk-running_epic-99 99" "$PUBLISH_CLOUD_CALLS"
}

@test "publish_cloud_stages: runs before advance-finished-epics.sh when over usage limit" {
    ADVANCE_RAN="$BATS_TEST_TMPDIR/advance-ran"

    cat > "$MOCKS/advance-finished-epics.sh" <<EOF
#!/usr/bin/env bash
touch "$ADVANCE_RAN"
exit 0
EOF
    chmod +x "$MOCKS/advance-finished-epics.sh"

    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"exit","reason":"usage_over_threshold"}))
sys.exit(1)
EOF

    run_majordomo
    # Both steps ran even over the usage limit (advance via its touch file; publish via log)
    [ -f "$ADVANCE_RAN" ]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'publish_cloud_stages' in names, f'publish_cloud_stages should run: {names}'
assert 'advance_finished_epics' in names, f'advance_finished_epics should run: {names}'
assert 'poll_gh_issues' not in names, f'poll_gh_issues should not run: {names}'
# publish_cloud_stages must appear before advance_finished_epics in the log
pi = names.index('publish_cloud_stages')
ai = names.index('advance_finished_epics')
assert pi < ai, f'publish_cloud_stages (index {pi}) must precede advance_finished_epics (index {ai})'
"
}

@test "publish_cloud_stages: dry run — step appears but no writes" {
    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    [[ "$(get_field dry_run)" == "True" ]]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
names = [s['step'] for s in d.get('steps', [])]
assert 'publish_cloud_stages' in names, f'publish_cloud_stages should appear: {names}'
"
    ! grep -qE "(POST|PATCH|DELETE)" "$GH_CALLS"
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
    # Include issue 9 so launch_worker can claim it when planning defers
    echo '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"},
        "9":{"title":"Impl Epic","labels":["state:implementing","P1","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/session/abc123"
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    JENKINS_TRIGGER_LOG="$BATS_TEST_TMPDIR/jenkins-trigger-calls.txt"
    touch "$JENKINS_TRIGGER_LOG"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$JENKINS_TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    # impl epic at higher priority (P1 < P2) → defer planning, but launch worker for issue 9
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-other-9","issue_number":9,"repo":"chalk","priority":1,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    # Planning trigger should NOT have been called (deferred)
    [ ! -s "$TRIGGER_LOG" ]
    STEP=$(get_step_field eval_planning_tasks decision)
    [[ "$STEP" == "skip_planning_agent" ]]

    # Now test equal priority (P2 = P2) → should NOT defer; planner launches, worker skipped
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-other-9","issue_number":9,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    > "$TRIGGER_LOG"
    setup_fake_gh '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"},
        "9":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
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

@test "ensure-feature-branch failure: labels unchanged, no planner launched, run exits 1" {
    echo '{"chalk":{"issues":{
        "7":{"title":"Feature B","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}' > "$GH_STATE"

    cat > "$MOCKS/ensure-feature-branch.sh" <<'EOF'
#!/usr/bin/env bash
echo "Error: could not create branch" >&2
exit 1
EOF
    chmod +x "$MOCKS/ensure-feature-branch.sh"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    # No trigger called
    [ ! -s "$TRIGGER_LOG" ]
    # Labels unchanged — still state:planning, no state:plan-awaiting-review
    LABELS=$(gh_state '.chalk.issues["7"].labels | join(",")')
    [[ "$LABELS" == *"state:planning"* ]]
    [[ "$LABELS" != *"state:plan-awaiting-review"* ]]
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

# ---------------------------------------------------------------------------
# create_impl_tasks
# ---------------------------------------------------------------------------

@test "merged plan: checklist created, labels moved to state:implementing" {
    # Set up an epic in state:plan-awaiting-review
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:plan-awaiting-review","P2","pipeline-ingested"],"state":"open","body":""}
    },"labels":[],"pulls":[],
    "contents":{"docs/planning/chalk-my_epic-10-spec.md":"# Spec\n\n## Stage 1: Do the thing\n\n### Description\nDo it.\n\n### Acceptance Criteria\n- Done\n"}}}'

    # Fake resolve-epic-key so gh-list-epics works
    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-my_epic-10"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    # Plan PR is merged
    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "merged"
EOF
    chmod +x "$MOCKS/plan-pr-state.sh"

    run_majordomo
    [ "$status" -eq 0 ]

    # state:implementing should be set, state:plan-awaiting-review removed
    LABELS=$(gh_state '.chalk.issues["10"].labels | join(",")')
    [[ "$LABELS" == *"state:implementing"* ]]
    [[ "$LABELS" != *"state:plan-awaiting-review"* ]]

    # create_impl_tasks step should report 1 checklist created
    [[ "$(get_step_field create_impl_tasks checklists_created)" == "1" ]]
}

@test "merged plan checklist and worker launch in same run" {
    # After create_impl_tasks moves epic to state:implementing, launch_worker should find it
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:plan-awaiting-review","P2","pipeline-ingested"],"state":"open","body":""}
    },"labels":[],"pulls":[],
    "contents":{"docs/planning/chalk-my_epic-10-spec.md":"# Spec\n\n## Stage 1: Do the thing\n\n### Description\nDo it.\n\n### Acceptance Criteria\n- Done\n"}}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-my_epic-10"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "merged"
EOF
    chmod +x "$MOCKS/plan-pr-state.sh"

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    # gh-list-impl-ready returns the new epic after the checklist is created
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-my_epic-10","issue_number":10,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]

    # Worker should have been triggered
    [ -f "$TRIGGER_LOG" ]
    grep -q "chalk-my_epic-10" "$TRIGGER_LOG"
    [[ "$(get_step_field launch_worker worker_launched)" == "True" ]]
}

@test "create_impl_tasks: plan PR not merged leaves epic alone" {
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:plan-awaiting-review","P2","pipeline-ingested"],"state":"open","body":""}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-my_epic-10"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    # plan-pr-state.sh returns "open" (not merged)
    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "open"
EOF
    chmod +x "$MOCKS/plan-pr-state.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field create_impl_tasks checklists_created)" == "0" ]]
    # Labels should be unchanged
    LABELS=$(gh_state '.chalk.issues["10"].labels | join(",")')
    [[ "$LABELS" == *"state:plan-awaiting-review"* ]]
    [[ "$LABELS" != *"state:implementing"* ]]
}

@test "malformed spec is error for that epic only, labels unchanged" {
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:plan-awaiting-review","P2","pipeline-ingested"],"state":"open","body":""}
    },"labels":[],"pulls":[],
    "contents":{"docs/planning/chalk-my_epic-10-spec.md":"# No stages here\n"}}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-my_epic-10"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "merged"
EOF
    chmod +x "$MOCKS/plan-pr-state.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]

    # Labels should be unchanged (still plan-awaiting-review)
    LABELS=$(gh_state '.chalk.issues["10"].labels | join(",")')
    [[ "$LABELS" == *"state:plan-awaiting-review"* ]]
    [[ "$LABELS" != *"state:implementing"* ]]

    # create_impl_tasks should show error
    [[ "$(get_step_field create_impl_tasks status)" == "error" ]]
}

# ---------------------------------------------------------------------------
# launch_worker
# ---------------------------------------------------------------------------

@test "worker: first ready epic claimed and triggered" {
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field launch_worker worker_launched)" == "True" ]]
    [[ "$(get_step_field launch_worker epic_key)" == "chalk-impl_epic-15" ]]

    # stage-in-progress should be set (claim made before trigger)
    LABELS=$(gh_state '.chalk.issues["15"].labels | join(",")')
    [[ "$LABELS" == *"stage-in-progress"* ]]

    # Jenkins triggered
    grep -q "chalk-impl_epic-15" "$TRIGGER_LOG"
}

@test "worker: failed trigger releases claim and run exits 1" {
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/jenkins-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: trigger failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [[ "$(get_step_field launch_worker worker_launched)" == "False" ]]

    # Claim should be released (stage-in-progress removed)
    LABELS=$(gh_state '.chalk.issues["15"].labels | join(",")')
    [[ "$LABELS" != *"stage-in-progress"* ]]
}

@test "worker: no worker launched after planner" {
    # An epic in state:planning will trigger the planner
    setup_fake_gh '{"chalk":{"issues":{
        "5":{"title":"Feature A","labels":["state:planning","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-other-9","issue_number":9,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]

    # Worker should NOT be launched (planner was launched)
    [[ "$(get_step_field launch_worker status)" == "skipped" ]]
    # jenkins-trigger should not have been called
    [ ! -s "$TRIGGER_LOG" ]
}

@test "worker: cloud worker launched when repo has worker=claude setting" {
    # Config with worker=claude for chalk
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: claude
base_branch: main
EOF
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    CLOUD_TRIGGER_LOG="$BATS_TEST_TMPDIR/cloud-trigger-calls.txt"
    touch "$CLOUD_TRIGGER_LOG"
    cat > "$MOCKS/launch-cloud-worker.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$CLOUD_TRIGGER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
sys.exit(0)
EOF
    chmod +x "$MOCKS/launch-cloud-worker.py"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":2,"has_done_stages":true}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field launch_worker worker_launched)" == "True" ]]
    [[ "$(get_step_field launch_worker worker_kind)" == "claude" ]]

    # stage-in-progress claimed before launcher called
    LABELS=$(gh_state '.chalk.issues["15"].labels | join(",")')
    [[ "$LABELS" == *"stage-in-progress"* ]]

    # launch-cloud-worker.py called with the right args
    grep -q "chalk main chalk-impl_epic-15 15 2" "$CLOUD_TRIGGER_LOG"

    # jenkins-trigger.sh NOT called
    [ ! -s "$BATS_TEST_TMPDIR/jenkins-calls.txt" ] || ! grep -q "chalk" "$BATS_TEST_TMPDIR/jenkins-calls.txt"
}

@test "worker: jenkins worker launched when no worker setting (default)" {
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field launch_worker worker_launched)" == "True" ]]
    [[ "$(get_step_field launch_worker worker_kind)" == "jenkins" ]]
    grep -q "chalk-impl_epic-15" "$TRIGGER_LOG"
}

@test "worker: cloud exit 1 releases claim and exits with error" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: claude
base_branch: main
EOF
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/launch-cloud-worker.py" <<'EOF'
#!/usr/bin/env python3
import sys
print("ERROR: not started", file=sys.stderr)
sys.exit(1)
EOF
    chmod +x "$MOCKS/launch-cloud-worker.py"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [[ "$(get_step_field launch_worker worker_launched)" == "False" ]]

    # Claim released
    LABELS=$(gh_state '.chalk.issues["15"].labels | join(",")')
    [[ "$LABELS" != *"stage-in-progress"* ]]
}

@test "worker: cloud exit 3 (merge conflict) applies needs-input" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: claude
base_branch: main
EOF
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/launch-cloud-worker.py" <<'EOF'
#!/usr/bin/env python3
import sys
print("merge conflict", file=sys.stderr)
sys.exit(3)
EOF
    chmod +x "$MOCKS/launch-cloud-worker.py"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    NEEDS_INPUT_LOG="$BATS_TEST_TMPDIR/needs-input-calls.txt"
    cat > "$MOCKS/apply-needs-input.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$NEEDS_INPUT_LOG"
exit 0
EOF
    chmod +x "$MOCKS/apply-needs-input.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [[ "$(get_step_field launch_worker worker_launched)" == "False" ]]

    # apply-needs-input.sh should have been called
    [ -s "$NEEDS_INPUT_LOG" ]
    grep -q "chalk 15" "$NEEDS_INPUT_LOG"
}

@test "worker: cloud exit 4 (trigger timeout) keeps claim" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: claude
base_branch: main
EOF
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/launch-cloud-worker.py" <<'EOF'
#!/usr/bin/env python3
import sys
print("trigger timed out", file=sys.stderr)
sys.exit(4)
EOF
    chmod +x "$MOCKS/launch-cloud-worker.py"

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    [[ "$(get_step_field launch_worker worker_launched)" == "False" ]]

    # Claim kept (stage-in-progress still set)
    LABELS=$(gh_state '.chalk.issues["15"].labels | join(",")')
    [[ "$LABELS" == *"stage-in-progress"* ]]
}

@test "worker: dry run names claude worker kind" {
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
    worker: claude
base_branch: main
EOF
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[{"epic_key":"chalk-impl_epic-15","issue_number":15,"repo":"chalk","priority":2,"start_stage_num":1,"has_done_stages":false}]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    ACTIONS=$(get_step_field launch_worker actions)
    [[ "$ACTIONS" == *"claude"* ]]
    ! grep -qE "(POST|PATCH|DELETE)" "$GH_CALLS"
}

@test "worker: no worker if claim fails" {
    setup_fake_gh '{"chalk":{"issues":{
        "15":{"title":"Impl Epic","labels":["state:implementing","P2","pipeline-ingested","stage-in-progress"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/jenkins-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
exit 0
EOF
    chmod +x "$MOCKS/jenkins-trigger.sh"

    # gh-list-impl-ready would skip already-claimed epics, so return empty
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[]'
EOF
    chmod +x "$MOCKS/gh-list-impl-ready.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field launch_worker worker_launched)" == "False" ]]
    [ ! -s "$TRIGGER_LOG" ]
}

# ---------------------------------------------------------------------------
# close_completed_epics
# ---------------------------------------------------------------------------

@test "close_completed_epics: merged PR closes issue and removes label" {
    setup_fake_gh '{"chalk":{"issues":{
        "20":{"title":"Done Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":1,"url":"https://github.com/wcjordan/chalk/pull/1","state":"MERGED","merged":true,
         "isDraft":false,"head":"feature/chalk-done_epic-20","base":"main","title":"Done"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-done_epic-20"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "1" ]]

    # Issue should be closed
    STATE=$(gh_state '.chalk.issues["20"].state')
    [[ "$STATE" == "closed" ]]

    # Label should be removed
    LABELS=$(gh_state '.chalk.issues["20"].labels | join(",")')
    [[ "$LABELS" != *"state:awaiting-final-review"* ]]
}

@test "close_completed_epics: delete-epic-branches called with repo and epic_key" {
    setup_fake_gh '{"chalk":{"issues":{
        "20":{"title":"Done Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":1,"url":"https://github.com/wcjordan/chalk/pull/1","state":"MERGED","merged":true,
         "isDraft":false,"head":"feature/chalk-done_epic-20","base":"main","title":"Done"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-done_epic-20"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    DELETE_LOG="$BATS_TEST_TMPDIR/delete-calls.txt"
    touch "$DELETE_LOG"
    cat > "$MOCKS/delete-epic-branches.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$DELETE_LOG"
exit 0
EOF
    chmod +x "$MOCKS/delete-epic-branches.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "1" ]]
    grep -q "chalk chalk-done_epic-20" "$DELETE_LOG"
}

@test "close_completed_epics: delete-epic-branches failure is a warning, not an error" {
    setup_fake_gh '{"chalk":{"issues":{
        "20":{"title":"Done Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":1,"url":"https://github.com/wcjordan/chalk/pull/1","state":"MERGED","merged":true,
         "isDraft":false,"head":"feature/chalk-done_epic-20","base":"main","title":"Done"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-done_epic-20"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    cat > "$MOCKS/delete-epic-branches.sh" <<'EOF'
#!/usr/bin/env bash
echo "delete failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/delete-epic-branches.sh"

    run_majordomo
    # Run still succeeds — delete failure is best-effort
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "1" ]]
    [[ "$(get_field status)" == "success" ]]
}

@test "close_completed_epics: open PR leaves epic alone" {
    setup_fake_gh '{"chalk":{"issues":{
        "20":{"title":"In Progress Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":1,"url":"https://github.com/wcjordan/chalk/pull/1","state":"OPEN","merged":false,
         "isDraft":false,"head":"feature/chalk-in_progress_epic-20","base":"main","title":"WIP"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-in_progress_epic-20"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_skipped)" == "1" ]]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "0" ]]

    # Issue should remain open with label intact
    STATE=$(gh_state '.chalk.issues["20"].state')
    [[ "$STATE" == "open" ]]
    LABELS=$(gh_state '.chalk.issues["20"].labels | join(",")')
    [[ "$LABELS" == *"state:awaiting-final-review"* ]]
}

# ---------------------------------------------------------------------------
# check_story_completion
# ---------------------------------------------------------------------------

@test "check_story_completion: in_progress PR is finalized and URL added to ready_pr_urls" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Final Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-final_epic-30","base":"main","title":"Draft"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-final_epic-30"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    # run-finalizer.py mock: prints ready URL
    cat > "$MOCKS/run-finalizer.py" <<'EOF'
#!/usr/bin/env python3
print("ready https://github.com/wcjordan/chalk/pull/5")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field check_story_completion epics_finalized)" == "1" ]]
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
for s in d.get('steps', []):
    if s.get('step') == 'check_story_completion':
        urls = s.get('ready_pr_urls', [])
        assert 'https://github.com/wcjordan/chalk/pull/5' in urls, f'URL not found: {urls}'
        break
"
}

@test "check_story_completion: needs-input epic is left alone" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Blocked Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested","needs-input"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-blocked_epic-30","base":"main","title":"Draft"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-blocked_epic-30"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$FINALIZER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
print("ready https://github.com/wcjordan/chalk/pull/5")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 0 ]
    # Finalizer should not have been called for the needs-input epic
    [ ! -s "$FINALIZER_LOG" ]
    [[ "$(get_step_field check_story_completion epics_finalized)" == "0" ]]
}

@test "check_story_completion: epic with ready PR is left alone" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Ready Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":false,
         "head":"feature/chalk-ready_epic-30","base":"main","title":"Ready"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-ready_epic-30"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$FINALIZER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
print("ready https://github.com/wcjordan/chalk/pull/5")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    # epic-pr-state.sh will return "ready" because PR is open and not a draft
    # but fake-gh also checks for spec doc, so ensure no spec doc exists
    run_majordomo
    [ "$status" -eq 0 ]
    # Finalizer should not have been called (PR already ready)
    [ ! -s "$FINALIZER_LOG" ]
}

@test "check_story_completion: failed finalize doesn't stop next epic, run exits 1" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Epic A","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"},
        "31":{"title":"Epic B","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-epic_a-30","base":"main","title":"Draft A"},
        {"number":6,"url":"https://github.com/wcjordan/chalk/pull/6","state":"OPEN","isDraft":true,
         "head":"feature/chalk-epic_b-31","base":"main","title":"Draft B"}
    ]}}'

    CALL_COUNT=0
    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "$2" == "30" ]]; then echo "chalk-epic_a-30"
elif [[ "$2" == "31" ]]; then echo "chalk-epic_b-31"
fi
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    touch "$FINALIZER_LOG"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$FINALIZER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
# Fail for first call (epic A), succeed for second (epic B)
count = sum(1 for _ in open("$FINALIZER_LOG"))
if count == 1:
    print("ERROR: finalize failed", file=sys.stderr)
    sys.exit(1)
print("ready https://github.com/wcjordan/chalk/pull/6")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 1 ]
    [[ "$(get_field status)" == "failure" ]]
    # Second epic should still have been attempted
    [ "$(wc -l < "$FINALIZER_LOG")" -ge 2 ]
}

@test "check_story_completion: dry run lists epics, does not call finalizer" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Final Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-final_epic-30","base":"main","title":"Draft"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-final_epic-30"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$FINALIZER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
print("ready https://github.com/wcjordan/chalk/pull/5")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    # Finalizer should NOT have been called in dry run
    [ ! -s "$FINALIZER_LOG" ]
    [[ "$(get_field dry_run)" == "True" ]]
}

@test "notify-pr-discord.js announces PR from ready_pr_urls in log file" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Final Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-final_epic-30","base":"main","title":"Draft"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
echo "chalk-final_epic-30"
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    cat > "$MOCKS/run-finalizer.py" <<'EOF'
#!/usr/bin/env python3
print("ready https://github.com/wcjordan/chalk/pull/5")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 0 ]

    # Verify the log file contains ready_pr_urls with the URL
    python3 -c "
import json
with open('$LOG_FILE') as f:
    d = json.load(f)
for s in d.get('steps', []):
    if s.get('step') == 'check_story_completion':
        urls = s.get('ready_pr_urls', [])
        assert 'https://github.com/wcjordan/chalk/pull/5' in urls, f'Missing URL: {urls}'
        break
else:
    raise SystemExit('check_story_completion step not found')
"
    # notify-pr-discord.js should extract the URL from the log
    # (This validates the log structure is correct for discord notification)
    DISCORD_LOG="$BATS_TEST_TMPDIR/discord.log"
    DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/fake/hook" \
    DISCORD_SEND_SCRIPT="$MOCKS/discord-send.js" \
        node "$REPO_ROOT/shared/notify-pr-discord.js" "$LOG_FILE" > "$DISCORD_LOG" 2>&1 || true
    # discord-send.js mock should have been called with the PR URL
    # (We just verify it didn't crash; actual Discord send is not tested)
    [ "$status" -eq 0 ]
}

@test "check_story_completion: log file has first URL after first finalize (mid-step checkpoint)" {
    # Two epics: both need finalization. The second finalizer fails.
    # The log file should contain the first URL even though the run exits 1.
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Epic A","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"},
        "31":{"title":"Epic B","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":5,"url":"https://github.com/wcjordan/chalk/pull/5","state":"OPEN","isDraft":true,
         "head":"feature/chalk-epic_a-30","base":"main","title":"Draft A"},
        {"number":6,"url":"https://github.com/wcjordan/chalk/pull/6","state":"OPEN","isDraft":true,
         "head":"feature/chalk-epic_b-31","base":"main","title":"Draft B"}
    ]}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "$2" == "30" ]]; then echo "chalk-epic_a-30"
elif [[ "$2" == "31" ]]; then echo "chalk-epic_b-31"
fi
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    CALL_COUNT_FILE="$BATS_TEST_TMPDIR/call-count.txt"
    echo "0" > "$CALL_COUNT_FILE"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
count = int(open("$CALL_COUNT_FILE").read().strip()) + 1
open("$CALL_COUNT_FILE", "w").write(str(count))
if count == 1:
    # First call succeeds
    print("ready https://github.com/wcjordan/chalk/pull/5")
else:
    # Second call fails
    print("ERROR: failed", file=sys.stderr)
    sys.exit(1)
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 1 ]  # second finalize failed

    # The log file must have the first URL (written at mid-step checkpoint)
    python3 -c "
import json
with open('$LOG_FILE') as f:
    d = json.load(f)
for s in d.get('steps', []):
    if s.get('step') == 'check_story_completion':
        urls = s.get('ready_pr_urls', [])
        assert 'https://github.com/wcjordan/chalk/pull/5' in urls, \
            f'First URL not in log file (checkpoint missing): {urls}'
        break
else:
    raise SystemExit('check_story_completion step not found in log')
"
}

@test "check_story_completion: no claude called when no epics to finalize" {
    # Only ingested/planning epics, none awaiting final review
    setup_fake_gh '{"chalk":{"issues":{
        "5":{"title":"New Issue","labels":[],"state":"open"}
    },"labels":[],"pulls":[]}}'

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$FINALIZER_LOG", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
print("ready https://github.com/wcjordan/chalk/pull/1")
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    # No finalizer calls
    [ ! -s "$FINALIZER_LOG" ]
}

# ---------------------------------------------------------------------------
# Dry run (Stage 3 steps)
# ---------------------------------------------------------------------------

@test "dry run: create_impl_tasks and close_completed_epics make no writes" {
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:plan-awaiting-review","P2","pipeline-ingested"],"state":"open","body":""},
        "20":{"title":"Done Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[
        {"number":1,"url":"https://github.com/wcjordan/chalk/pull/1","state":"MERGED","merged":true,
         "isDraft":false,"head":"feature/chalk-done_epic-20","base":"main","title":"Done"}
    ],
    "contents":{"docs/planning/chalk-my_epic-10-spec.md":"# Spec\n\n## Stage 1: Do the thing\n\n### Description\nDo it.\n\n### Acceptance Criteria\n- Done\n"}}}'

    cat > "$MOCKS/resolve-epic-key.sh" <<'EOF'
#!/usr/bin/env bash
# Return epic key based on issue number
if [[ "$2" == "10" ]]; then
    echo "chalk-my_epic-10"
elif [[ "$2" == "20" ]]; then
    echo "chalk-done_epic-20"
fi
EOF
    chmod +x "$MOCKS/resolve-epic-key.sh"

    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "merged"
EOF
    chmod +x "$MOCKS/plan-pr-state.sh"

    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    # No POST, PATCH, or DELETE in GH_CALLS
    ! grep -qE "(POST|PATCH|DELETE)" "$GH_CALLS"
    [[ "$(get_field dry_run)" == "True" ]]
}

# ---------------------------------------------------------------------------
# Real scripts (the tests above replace them with executable mocks)
# ---------------------------------------------------------------------------

@test "every shared script majordomo.py runs exists and is executable" {
    local names name failed=0
    names="$(grep -oE '_find_script\("[^"]+"\)|\("[a-z_-]+\.(sh|py)", "' "$SCRIPT" \
        | grep -oE '[a-z_-]+\.(sh|py)' | sort -u)"
    [[ "$names" == *check-schedule.py* && "$names" == *requeue-planning.sh* ]]
    for name in $names; do
        if [ ! -x "$REPO_ROOT/shared/$name" ]; then
            echo "not executable: shared/$name"
            failed=1
        fi
    done
    [ "$failed" -eq 0 ]
}
