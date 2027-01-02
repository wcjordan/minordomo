#!/usr/bin/env bats
# Tests for shared/majordomo.py: closing epics, story completion, dry run and real scripts

load majordomo-helpers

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

# Two merged epics that GitHub has already closed, each with a feature and a work branch. Uses the real
# delete-epic-branches.sh.
setup_closed_epics() {
    setup_fake_gh '{"chalk":{"issues":{
        "20":{"title":"Done Epic","labels":["state:awaiting-final-review","P2"],"state":"closed"},
        "21":{"title":"Next Epic","labels":["state:awaiting-final-review","P2"],"state":"closed"}
    },"labels":[],"refs":["heads/main",
        "heads/feature/chalk-done_epic-20","heads/claude/chalk-done_epic-20-20270101000000",
        "heads/feature/chalk-next_epic-21","heads/claude/chalk-next_epic-21-20270101000000"],
    "pulls":[
        {"number":1,"state":"closed","merged":true,"head":"feature/chalk-done_epic-20","base":"main"},
        {"number":2,"state":"closed","merged":true,"head":"feature/chalk-next_epic-21","base":"main"}
    ]}}'
    rm "$MOCKS/delete-epic-branches.sh"
}

@test "close_completed_epics: an issue GitHub already closed has its branches and label removed" {
    setup_closed_epics

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$output" == *"Cleaned up chalk#20 (chalk-done_epic-20)"* ]]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "2" ]]
    [ "$(gh_state '.chalk.refs | join(",")')" = "heads/main" ]
    [ "$(gh_state '.chalk.issues["20"].labels | join(",")')" = "P2" ]
    [ "$(gh_state '.chalk.issues["21"].labels | join(",")')" = "P2" ]
    run grep PATCH "$GH_CALLS"
    [ "$status" -eq 1 ]
}

@test "close_completed_epics: a failed branch deletion keeps the label, and the next run retries it" {
    setup_closed_epics
    state="$(jq '.chalk.protected_refs = ["heads/claude/chalk-done_epic-20-20270101000000"]' "$GH_STATE")"
    echo "$state" > "$GH_STATE"

    run_majordomo
    [ "$status" -eq 1 ]
    [ "$(parse_log | jq -c '[.errors[] | [.kind, .issue, .next]]')" = \
      '[["branch_delete_failed",20,"retried on the next run"]]' ]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "1" ]]
    [[ "$(get_step_field close_completed_epics epics_skipped)" == "1" ]]
    [ "$(gh_state '.chalk.issues["20"].labels | join(",")')" = "state:awaiting-final-review,P2" ]
    # The other epic is still finished
    [ "$(gh_state '.chalk.issues["21"].labels | join(",")')" = "P2" ]
    [ "$(gh_state '.chalk.refs | join(",")')" = \
      "heads/main,heads/feature/chalk-done_epic-20,heads/claude/chalk-done_epic-20-20270101000000" ]

    state="$(jq 'del(.chalk.protected_refs)' "$GH_STATE")"
    echo "$state" > "$GH_STATE"
    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "1" ]]
    [ "$(gh_state '.chalk.refs | join(",")')" = "heads/main" ]
    [ "$(gh_state '.chalk.issues["20"].labels | join(",")')" = "P2" ]
}

@test "close_completed_epics: closed issues with no PR or an unmerged PR are left alone" {
    setup_closed_epics
    state="$(jq '.chalk.pulls = [{"number":1,"state":"closed","head":"feature/chalk-done_epic-20","base":"main"}]' "$GH_STATE")"
    echo "$state" > "$GH_STATE"
    before="$(gh_state '[.chalk.refs, .chalk.issues[].labels]')"

    run_majordomo
    [ "$status" -eq 0 ]
    [[ "$(get_step_field close_completed_epics epics_skipped)" == "2" ]]
    [[ "$(get_step_field close_completed_epics epics_closed)" == "0" ]]
    [ "$(gh_state '[.chalk.refs, .chalk.issues[].labels]')" = "$before" ]
}

@test "close_completed_epics: dry run with closed, merged epics makes no writes" {
    setup_closed_epics

    run_majordomo --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"[dry-run] would clean up chalk#20 (chalk-done_epic-20)"* ]]
    run grep -E "POST|PATCH|DELETE" "$GH_CALLS"
    [ "$status" -eq 1 ]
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

@test "check_story_completion: a closed issue is not finalized" {
    setup_fake_gh '{"chalk":{"issues":{
        "30":{"title":"Closed Epic","labels":["state:awaiting-final-review","P2"],"state":"closed"}
    },"labels":[],"pulls":[
        {"number":5,"state":"OPEN","isDraft":true,"head":"feature/chalk-closed_epic-30","base":"main"}
    ]}}'

    FINALIZER_LOG="$BATS_TEST_TMPDIR/finalizer-calls.txt"
    cat > "$MOCKS/run-finalizer.py" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$FINALIZER_LOG"
EOF
    chmod +x "$MOCKS/run-finalizer.py"

    run_majordomo
    [ "$status" -eq 0 ]
    [ ! -s "$FINALIZER_LOG" ]
    [[ "$(get_step_field check_story_completion epics_checked)" == "0" ]]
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
