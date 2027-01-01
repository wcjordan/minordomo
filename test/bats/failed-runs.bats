#!/usr/bin/env bats
# Tests for shared/failed-runs.py

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
    export REPO_ROOT TMP_DIR
    export PATH="$TMP_DIR:$PATH"

    export JENKINS_USERNAME="test-user"
    export JENKINS_API_KEY="test-key"
    export ROOT_DOMAIN="example.com"
    export BASE_BRANCH="main"

    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
  - repo: chalk
  - repo: gcp-setup
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FAILED_RUNS_CONFIG_PATH="$TMP_DIR/config.yaml"

    mkdir -p "$TMP_DIR/responses"

    # NOW anchor: 2026-01-10T12:00:00Z
    # Builds timestamped within 7 days (>= 2026-01-03T12:00:00Z) are in-window
    NOW="2026-01-10T12:00:00Z"
    WITHIN_WINDOW_TS="1767621600000"  # 2026-01-05T14:00:00Z in ms
    OLD_TS="1766883600000"            # 2025-12-28T01:00:00Z in ms (> 7 days old)
    export NOW WITHIN_WINDOW_TS OLD_TS

    # Default: all three jobs return empty build lists
    for job in majordomo minordomo-steps minordomo-sweep; do
        echo '{"allBuilds":[]}' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
    done

    # Fake jenkins-get.sh: looks up responses by path (/ replaced with _), and
    # applies the {start,end} range of a build list request as Jenkins does
    cat > "$TMP_DIR/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${TMP_DIR}/responses/\${key}"
if [[ "\${2:-}" =~ ^allBuilds.*\{([0-9]+),([0-9]+)\}\$ ]]; then
    echo "\$path \${BASH_REMATCH[1]},\${BASH_REMATCH[2]}" >> "${TMP_DIR}/list_requests"
    jq ".allBuilds |= .[\${BASH_REMATCH[1]}:\${BASH_REMATCH[2]}]" "\$response_file"
    exit
fi
if [[ -f "\$response_file" ]]; then
    cat "\$response_file"
    exit 0
fi
echo '{}' >&2
exit 404
FAKE
    chmod +x "$TMP_DIR/jenkins-get.sh"

    SCRIPT="$REPO_ROOT/shared/failed-runs.py"
    export SCRIPT
}

teardown() {
    rm -rf "$TMP_DIR"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# Write a build list for a job
set_builds() {
    local job="$1" json="$2"
    printf '%s\n' "$json" > "$TMP_DIR/responses/job_${job}_job_main_api_json"
}

# Write a build detail file, with the run log as the description string
# and optional JSON actions array.
set_build_detail() {
    local job="$1" number="$2" run_log_str="$3" actions="${4:-[]}"
    local outfile="$TMP_DIR/responses/job_${job}_job_main_${number}_api_json"
    jq -n --arg desc "$run_log_str" --argjson acts "$actions" \
        '{"description": $desc, "actions": $acts}' > "$outfile"
}

# Write a wfapi/describe response
set_wfapi() {
    local job="$1" number="$2" json="$3"
    printf '%s\n' "$json" > "$TMP_DIR/responses/job_${job}_job_main_${number}_wfapi_describe"
}

# Build a run log JSON string with one structured error
make_run_log() {
    local step="$1" kind="$2" message="${3:-test message}"
    printf '{"status":"failure","errors":[{"step":"%s","kind":"%s","message":"%s","next":"retry"}]}' \
        "$step" "$kind" "$message"
}

# Build a run log with retried: false
make_run_log_no_retry() {
    local step="$1" kind="$2"
    printf '{"status":"failure","errors":[{"step":"%s","kind":"%s","message":"m","next":"n","retried":false}]}' \
        "$step" "$kind"
}

# Parse problems array from script output
problems_json() {
    echo "$1" | python3 -c "import json,sys; print(json.dumps(json.loads(sys.stdin.read())['problems']))"
}

errors_json() {
    echo "$1" | python3 -c "import json,sys; print(json.dumps(json.loads(sys.stdin.read())['errors']))"
}

warnings_json() {
    echo "$1" | python3 -c "import json,sys; print(json.dumps(json.loads(sys.stdin.read()).get('warnings', [])))"
}

# ---------------------------------------------------------------------------
# Majordomo run log
# ---------------------------------------------------------------------------

@test "failed-runs: majordomo FAILURE with structured error creates a problem" {
    local run_log
    run_log=$(make_run_log "ingest_issues" "config_load_failed" "bad config")
    set_builds "majordomo" \
        "{\"allBuilds\":[{\"number\":10,\"url\":\"https://j/10/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "majordomo" "10" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1 problem, got {len(probs)}: {probs}'
p = probs[0]
assert p['step'] == 'ingest_issues', f'step={p[\"step\"]}'
assert p['kind'] == 'config_load_failed', f'kind={p[\"kind\"]}'
assert p['job'] == 'majordomo', f'job={p[\"job\"]}'
assert len(p['runs']) == 1
assert p['runs'][0]['number'] == 10
"
}

@test "failed-runs: majordomo last_finished is set from most recent non-building build" {
    set_builds "majordomo" "{\"allBuilds\":[
        {\"number\":10,\"url\":\"https://j/10/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false},
        {\"number\":9,\"url\":\"https://j/9/\",\"result\":\"SUCCESS\",\"timestamp\":1735999200000,\"building\":false}
    ]}"
    set_build_detail "majordomo" "10" ""

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert 'majordomo' in d['last_finished'], f'missing majordomo last_finished: {d}'
"
}

# ---------------------------------------------------------------------------
# Worker run log
# ---------------------------------------------------------------------------

@test "failed-runs: worker run log produces problem with worker step" {
    # Simulate what publish-stage.sh emits after classifying worker failure
    local run_log='{"status":"failure","errors":[{"step":"worker_tests","kind":"worker_failed","message":"tests failed","next":"fix tests","repo":"minordomo","issue":42}]}'
    local actions='[{"_class":"hudson.model.ParametersAction","parameters":[{"name":"EPIC_KEY","value":"minordomo-add_feat-42"}]}]'
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":5,\"url\":\"https://j/5/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "5" "$run_log" "$actions"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {len(probs)}: {probs}'
p = probs[0]
assert p['step'] == 'worker_tests', f'step={p[\"step\"]}'
assert p['kind'] == 'worker_failed', f'kind={p[\"kind\"]}'
assert 'minordomo' in p['key'], f'key={p[\"key\"]}'
assert p['runs'][0]['repo'] == 'minordomo', f'repo not set'
assert p['runs'][0]['issue'] == 42, f'issue not set'
"
}

@test "failed-runs: EPIC_KEY gives repo and issue to run" {
    local run_log='{"status":"failure","errors":[{"step":"worker_tests","kind":"worker_failed","message":"t","next":"n"}]}'
    local actions='[{"_class":"hudson.model.ParametersAction","parameters":[{"name":"EPIC_KEY","value":"chalk-fix_bug-99"}]}]'
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":7,\"url\":\"https://j/7/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "7" "$run_log" "$actions"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
r = probs[0]['runs'][0]
assert r['repo'] == 'chalk', f'repo={r.get(\"repo\")}'
assert r['issue'] == 99, f'issue={r.get(\"issue\")}'
"
}

# ---------------------------------------------------------------------------
# Aborted run
# ---------------------------------------------------------------------------

@test "failed-runs: ABORTED run creates aborted outcome problem" {
    set_builds "minordomo-sweep" \
        "{\"allBuilds\":[{\"number\":3,\"url\":\"https://j/3/\",\"result\":\"ABORTED\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-sweep" "3" ""
    set_wfapi "minordomo-sweep" "3" '{"stages":[{"name":"Sweep","status":"ABORTED"}]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {len(probs)}: {probs}'
p = probs[0]
assert p['kind'] == 'aborted', f'kind={p[\"kind\"]}'
assert p['job'] == 'minordomo-sweep'
"
}

@test "failed-runs: ABORTED run with structured errors yields both outcome and error problems" {
    local run_log
    run_log=$(make_run_log "publish_stage" "push_failed" "push failed")
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":8,\"url\":\"https://j/8/\",\"result\":\"ABORTED\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "8" "$run_log"
    set_wfapi "minordomo-steps" "8" '{"stages":[{"name":"Agent","status":"ABORTED"}]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
kinds = {p['kind'] for p in probs}
assert 'aborted' in kinds, f'no aborted problem: {kinds}'
assert 'push_failed' in kinds, f'no push_failed problem: {kinds}'
assert len(probs) == 2, f'expected 2 problems, got {len(probs)}: {probs}'
"
}

# ---------------------------------------------------------------------------
# Timeout
# ---------------------------------------------------------------------------

@test "failed-runs: ABORTED run with timeout cause creates timed_out problem" {
    set_builds "majordomo" \
        "{\"allBuilds\":[{\"number\":11,\"url\":\"https://j/11/\",\"result\":\"ABORTED\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    local actions='[{"_class":"jenkins.model.InterruptedBuildAction","causes":[{"_class":"org.jenkinsci.plugins.workflow.steps.TimeoutStepExecution$ExceededTimeout"}]}]'
    set_build_detail "majordomo" "11" "" "$actions"
    set_wfapi "majordomo" "11" '{"stages":[{"name":"Run","status":"IN_PROGRESS"}]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
kinds = [p['kind'] for p in probs]
assert 'timed_out' in kinds, f'expected timed_out in {kinds}'
assert 'aborted' not in kinds, f'should not have aborted when timed_out'
"
}

# ---------------------------------------------------------------------------
# Pod that never started (stage=none)
# ---------------------------------------------------------------------------

@test "failed-runs: FAILURE with wfapi returning empty stages gives none step" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":20,\"url\":\"https://j/20/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "20" ""
    set_wfapi "minordomo-steps" "20" '{"stages":[]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
p = probs[0]
assert p['step'] == 'none', f'step={p[\"step\"]}'
assert p['kind'] == 'failed', f'kind={p[\"kind\"]}'
"
}

@test "failed-runs: FAILURE with all stages NOT_EXECUTED gives none step" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":21,\"url\":\"https://j/21/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "21" ""
    set_wfapi "minordomo-steps" "21" '{"stages":[{"name":"Init","status":"NOT_EXECUTED"}]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
p = probs[0]
assert p['step'] == 'none', f'step={p[\"step\"]}'
"
}

# ---------------------------------------------------------------------------
# Missing wfapi
# ---------------------------------------------------------------------------

@test "failed-runs: FAILURE with unreachable wfapi gives unknown step" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":30,\"url\":\"https://j/30/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "30" ""
    # wfapi response not set → fake jenkins-get.sh returns 404

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
p = probs[0]
assert p['step'] == 'unknown', f'step={p[\"step\"]}'
assert p['kind'] == 'failed', f'kind={p[\"kind\"]}'
"
}

@test "failed-runs: unreachable wfapi produces a warning with job and build count" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":31,\"url\":\"https://j/31/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "31" ""
    # wfapi response not set → fake jenkins-get.sh returns 404

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    warns=$(warnings_json "$output")
    echo "$warns" | python3 -c "
import json, sys
warns = json.loads(sys.stdin.read())
assert len(warns) == 1, f'expected 1 warning, got {warns}'
w = warns[0]
assert w['job'] == 'minordomo-steps', f'job={w[\"job\"]}'
assert w['builds'] == 1, f'builds={w[\"builds\"]}'
assert w.get('first_error'), f'expected non-empty first_error: {w}'
assert 'jenkins-get.sh' in w['first_error'], f'expected jenkins-get.sh in first_error: {w[\"first_error\"]}'
"
}

@test "failed-runs: multiple wfapi failures in one job yield one warning with correct count" {
    set_builds "minordomo-steps" "{\"allBuilds\":[
        {\"number\":32,\"url\":\"https://j/32/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false},
        {\"number\":33,\"url\":\"https://j/33/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}
    ]}"
    set_build_detail "minordomo-steps" "32" ""
    set_build_detail "minordomo-steps" "33" ""
    # No wfapi responses set for either build

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    warns=$(warnings_json "$output")
    echo "$warns" | python3 -c "
import json, sys
warns = json.loads(sys.stdin.read())
assert len(warns) == 1, f'expected 1 warning (one per job), got {warns}'
w = warns[0]
assert w['builds'] == 2, f'expected 2 builds in warning, got {w[\"builds\"]}'
"
}

@test "failed-runs: working wfapi produces no warning" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":34,\"url\":\"https://j/34/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "34" ""
    set_wfapi "minordomo-steps" "34" '{"stages":[{"name":"Agent","status":"FAILED"}]}'

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    warns=$(warnings_json "$output")
    echo "$warns" | python3 -c "
import json, sys
warns = json.loads(sys.stdin.read())
assert len(warns) == 0, f'expected no warnings when wfapi works, got {warns}'
"
}

@test "failed-runs: wfapi failure still gives unknown/failed key (key stability)" {
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":35,\"url\":\"https://j/35/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "35" ""
    # wfapi response not set → fake jenkins-get.sh returns 404

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
p = probs[0]
assert p['key'] == 'minordomo-steps/unknown/failed', f'key={p[\"key\"]}'
"
}

# ---------------------------------------------------------------------------
# Problem grouping
# ---------------------------------------------------------------------------

@test "failed-runs: two runs with same step and kind form one problem" {
    local run_log
    run_log=$(make_run_log "publish_stage" "push_failed" "push failed")
    set_builds "minordomo-steps" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false},
        {\"number\":2,\"url\":\"https://j/2/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}
    ]}"
    set_build_detail "minordomo-steps" "1" "$run_log"
    set_build_detail "minordomo-steps" "2" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1 problem, got {len(probs)}: {probs}'
assert len(probs[0]['runs']) == 2, f'expected 2 runs, got {len(probs[0][\"runs\"])}'
"
}

@test "failed-runs: two runs with different kinds form two problems" {
    local rl1 rl2
    rl1=$(make_run_log "publish_stage" "push_failed" "push failed")
    rl2=$(make_run_log "publish_stage" "tick_failed" "tick failed")
    set_builds "minordomo-steps" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false},
        {\"number\":2,\"url\":\"https://j/2/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}
    ]}"
    set_build_detail "minordomo-steps" "1" "$rl1"
    set_build_detail "minordomo-steps" "2" "$rl2"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 2, f'expected 2 problems, got {len(probs)}: {probs}'
kinds = {p['kind'] for p in probs}
assert kinds == {'push_failed', 'tick_failed'}, f'kinds={kinds}'
"
}

# ---------------------------------------------------------------------------
# Builds outside the time window and by result
# ---------------------------------------------------------------------------

@test "failed-runs: successful builds are ignored" {
    set_builds "majordomo" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"SUCCESS\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}
    ]}"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 0, f'expected 0, got {probs}'
"
}

@test "failed-runs: running builds are ignored" {
    set_builds "majordomo" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":true}
    ]}"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 0, f'expected 0, got {probs}'
"
}

@test "failed-runs: UNSTABLE builds are ignored" {
    set_builds "majordomo" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"UNSTABLE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}
    ]}"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 0, f'expected 0, got {probs}'
"
}

@test "failed-runs: builds older than window_days are ignored" {
    local run_log
    run_log=$(make_run_log "ingest_issues" "config_load_failed" "bad config")
    set_builds "majordomo" "{\"allBuilds\":[
        {\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${OLD_TS},\"building\":false}
    ]}"
    set_build_detail "majordomo" "1" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 0, f'expected 0, got {probs}'
"
}

# ---------------------------------------------------------------------------
# One unreadable job doesn't hide the others
# ---------------------------------------------------------------------------

@test "failed-runs: unreadable job yields error but others still processed" {
    local run_log
    run_log=$(make_run_log "ingest_issues" "config_load_failed" "bad config")
    set_builds "majordomo" \
        "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "majordomo" "1" "$run_log"

    # Make minordomo-steps job list fail (remove its response file so fake returns 404)
    rm -f "$TMP_DIR/responses/job_minordomo-steps_job_main_api_json"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 1 ]  # exits 1 because there are errors
    probs=$(problems_json "$output")
    errs=$(errors_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) >= 1, f'majordomo problems should still appear: {probs}'
"
    echo "$errs" | python3 -c "
import json, sys
errs = json.loads(sys.stdin.read())
assert len(errs) >= 1, f'expected an error for minordomo-steps: {errs}'
kinds = [e['kind'] for e in errs]
assert 'jenkins_unreachable' in kinds, f'kinds={kinds}'
"
}

# ---------------------------------------------------------------------------
# Hostile step/kind values are normalized
# ---------------------------------------------------------------------------

@test "failed-runs: hostile step and kind values are normalized in key" {
    # step and kind with characters outside [a-z0-9_-]
    local run_log='{"status":"failure","errors":[{"step":"../../etc/passwd","kind":"EVIL<script>","message":"m","next":"n"}]}'
    set_builds "majordomo" \
        "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "majordomo" "1" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, re, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
key = probs[0]['key']
# Key should only contain [a-z0-9_/-] with max 40 chars per segment
segments = key.split('/')
for seg in segments:
    assert re.fullmatch(r'[a-z0-9_-]{0,40}', seg), f'bad segment: {seg!r}'
# Dangerous characters removed
assert '<script>' not in key
"
}

@test "failed-runs: step and kind segments are cut to 40 characters" {
    # 60-character step name
    local long_step
    long_step=$(python3 -c "print('a' * 60)")
    local run_log="{\"status\":\"failure\",\"errors\":[{\"step\":\"${long_step}\",\"kind\":\"somekind\",\"message\":\"m\",\"next\":\"n\"}]}"
    set_builds "majordomo" \
        "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "majordomo" "1" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1, got {probs}'
key = probs[0]['key']
segments = key.split('/')
for seg in segments:
    assert len(seg) <= 40, f'segment too long: {len(seg)} chars: {seg!r}'
"
}

# ---------------------------------------------------------------------------
# Deduplication
# ---------------------------------------------------------------------------

@test "failed-runs: a run is counted once per problem even if the log repeats the error" {
    # A run log that appears both as a JSON block and as a JSON line
    local rl='{"status":"failure","errors":[{"step":"publish_stage","kind":"push_failed","message":"m","next":"n"}]}'
    local combined
    combined="$(printf '```json\n%s\n```\n%s' "$rl" "$rl")"
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "1" "$combined"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
assert len(probs) == 1, f'expected 1 problem, got {probs}'
assert len(probs[0]['runs']) == 1, f'expected 1 run (deduped), got {len(probs[0][\"runs\"])}'
"
}

# ---------------------------------------------------------------------------
# retried: false propagation
# ---------------------------------------------------------------------------

@test "failed-runs: retried false from error is surfaced on the problem" {
    local run_log
    run_log=$(make_run_log_no_retry "publish_stage" "stage_out_of_range")
    set_builds "minordomo-steps" \
        "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"FAILURE\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    set_build_detail "minordomo-steps" "1" "$run_log"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    probs=$(problems_json "$output")
    echo "$probs" | python3 -c "
import json, sys
probs = json.loads(sys.stdin.read())
p = probs[0]
assert p.get('retried') is False, f'expected retried=False, got {p.get(\"retried\")}'
"
}

# ---------------------------------------------------------------------------
# Output structure
# ---------------------------------------------------------------------------

@test "failed-runs: output has problems, last_finished, warnings, errors keys" {
    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
assert 'problems' in d
assert 'last_finished' in d
assert 'warnings' in d
assert 'errors' in d
"
}

@test "failed-runs: last_finished has an entry for each readable job" {
    for job in majordomo minordomo-steps minordomo-sweep; do
        set_builds "$job" "{\"allBuilds\":[{\"number\":1,\"url\":\"https://j/1/\",\"result\":\"SUCCESS\",\"timestamp\":${WITHIN_WINDOW_TS},\"building\":false}]}"
    done

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
d = json.loads(sys.stdin.read())
lf = d['last_finished']
for job in ['majordomo', 'minordomo-steps', 'minordomo-sweep']:
    assert job in lf, f'missing {job} in last_finished: {lf}'
"
}

# ---------------------------------------------------------------------------
# Build list paging
# ---------------------------------------------------------------------------

# Write a list of <count> successful builds, newest first, spaced <minutes> apart,
# with the build at <failed_index> failed.
set_many_builds() {
    local job="$1" count="$2" minutes="$3" failed_index="$4"
    jq -n --argjson n "$count" --argjson m "$minutes" --argjson f "$failed_index" \
        --arg now "$NOW" '{allBuilds: [range($n) | {
            number: (1000 - .),
            url: "https://j/\(1000 - .)/",
            result: (if . == $f then "FAILURE" else "SUCCESS" end),
            timestamp: ((($now | fromdate) - (. + 1) * $m * 60) * 1000),
            building: false
        }]}' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
}

@test "failed-runs: finds failures beyond the first page of builds" {
    set_many_builds "majordomo" 400 30 120
    set_build_detail "majordomo" "880" "$(make_run_log "ingest_issues" "config_load_failed")"

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    [ "$(problems_json "$output" | jq -c '[.[].runs[].number]')" = "[880]" ]
}

@test "failed-runs: lists builds in small pages and stops once past the window" {
    # 4-hourly builds: 7 days is 42 builds, so the first page covers the window
    set_many_builds "minordomo-sweep" 400 240 399
    # Half-hourly builds: 7 days is 336 builds, so the seventh page passes the cutoff
    set_many_builds "majordomo" 1000 30 999

    run python3 "$SCRIPT" --now "$NOW"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^job/minordomo-sweep/' "$TMP_DIR/list_requests")" -eq 1 ]
    [ "$(grep -c '^job/majordomo/' "$TMP_DIR/list_requests")" -eq 7 ]
    grep -q '^job/majordomo/job/main/api/json 300,350$' "$TMP_DIR/list_requests"
}
