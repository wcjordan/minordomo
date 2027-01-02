#!/usr/bin/env bats
# Tests for shared/majordomo.py: create_impl_tasks and launch_worker

load majordomo-helpers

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
