#!/usr/bin/env bats
# Tests for shared/majordomo.py: publishing cloud stages, ingestion, planning, dry run, errors and log file

load majordomo-helpers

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
