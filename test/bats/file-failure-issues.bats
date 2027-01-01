#!/usr/bin/env bats
# Tests for shared/file-failure-issues.py

load fake-gh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT

    # Config for tests
    cat > "$BATS_TEST_TMPDIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
  - repo: chalk
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FILE_FAILURE_ISSUES_CONFIG_PATH="$BATS_TEST_TMPDIR/config.yaml"
    export FAILURE_REPORT_CONFIG_PATH="$BATS_TEST_TMPDIR/config.yaml"
    export FAILED_RUNS_CONFIG_PATH="$BATS_TEST_TMPDIR/config.yaml"

    # fake-gh.bash sets up PATH with mocks dir
    setup_fake_gh '{"minordomo":{"issues":{},"private":false},"chalk":{"private":false}}'

    # Fake failed-runs.py: place first on PATH
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"

    # Default: no problems, no errors, majordomo last_finished recent
    RECENT_ISO=$(python3 -c "
from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
    echo '[]' > "$MOCKS/problems.json"
    cat > "$MOCKS/failed-runs.py" << PYEOF
#!/usr/bin/env python3
import json, sys
with open("$MOCKS/problems.json") as f:
    problems = json.load(f)
print(json.dumps({
    "problems": problems,
    "last_finished": {"majordomo": "$RECENT_ISO"},
    "errors": []
}))
PYEOF
    chmod +x "$MOCKS/failed-runs.py"
    export PATH="$MOCKS:$PATH"

    SCRIPT="$REPO_ROOT/shared/file-failure-issues.py"
    export SCRIPT
}

teardown() {
    :
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

set_problems() {
    local json="$1"
    RECENT_ISO=$(python3 -c "
from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
    # Write problems JSON to a file so it can be loaded safely (avoids Python/JSON literal differences)
    printf '%s\n' "$json" > "$MOCKS/problems.json"
    cat > "$MOCKS/failed-runs.py" << PYEOF
#!/usr/bin/env python3
import json, sys
with open("$MOCKS/problems.json") as f:
    problems = json.load(f)
print(json.dumps({
    "problems": problems,
    "last_finished": {"majordomo": "$RECENT_ISO"},
    "errors": []
}))
PYEOF
    chmod +x "$MOCKS/failed-runs.py"
}

set_problems_with_last_finished() {
    local problems_json="$1" last_finished_json="$2"
    printf '%s\n' "$problems_json" > "$MOCKS/problems.json"
    printf '%s\n' "$last_finished_json" > "$MOCKS/last_finished.json"
    cat > "$MOCKS/failed-runs.py" << PYEOF
#!/usr/bin/env python3
import json, sys
with open("$MOCKS/problems.json") as f:
    problems = json.load(f)
with open("$MOCKS/last_finished.json") as f:
    last_finished = json.load(f)
print(json.dumps({
    "problems": problems,
    "last_finished": last_finished,
    "errors": []
}))
PYEOF
    chmod +x "$MOCKS/failed-runs.py"
}

set_jenkins_errors() {
    cat > "$MOCKS/failed-runs.py" << 'PYEOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({
    "problems": [],
    "last_finished": {},
    "errors": [{"step": "read_jenkins", "kind": "jenkins_unreachable", "message": "conn refused"}]
}), end="")
PYEOF
    chmod +x "$MOCKS/failed-runs.py"
}

set_jenkins_warnings() {
    local warnings_json="$1"
    RECENT_ISO=$(python3 -c "
from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
    printf '%s\n' "$warnings_json" > "$MOCKS/warnings.json"
    cat > "$MOCKS/failed-runs.py" << PYEOF
#!/usr/bin/env python3
import json, sys
with open("$MOCKS/warnings.json") as f:
    warnings = json.load(f)
print(json.dumps({
    "problems": [],
    "last_finished": {"majordomo": "$RECENT_ISO"},
    "warnings": warnings,
    "errors": []
}))
PYEOF
    chmod +x "$MOCKS/failed-runs.py"
}

make_problem() {
    # make_problem <key> <job> <step> <kind> <runs_json>
    python3 -c "
import json, sys
print(json.dumps({
    'key': sys.argv[1],
    'job': sys.argv[2],
    'step': sys.argv[3],
    'kind': sys.argv[4],
    'runs': json.loads(sys.argv[5]),
}))" "$1" "$2" "$3" "$4" "$5"
}

make_run() {
    python3 -c "
import json, sys
print(json.dumps({
    'number': int(sys.argv[1]),
    'url': sys.argv[2],
    'start_time': sys.argv[3],
}))" "$1" "$2" "$3"
}

gh_issue_count() {
    gh_state '.minordomo.issues | length'
}

gh_issue_labels() {
    local n="$1"
    gh_state ".minordomo.issues[\"$n\"].labels | sort | join(\",\")"
}

gh_issue_state() {
    local n="$1"
    gh_state ".minordomo.issues[\"$n\"].state"
}

gh_issue_body() {
    local n="$1"
    gh_state ".minordomo.issues[\"$n\"].body"
}

gh_issue_comments_count() {
    local n="$1"
    gh_state ".minordomo.issues[\"$n\"].comments | length"
}

gh_issue_comment_body() {
    local n="$1" idx="${2:-0}"
    gh_state ".minordomo.issues[\"$n\"].comments[$idx].body"
}

parse_step() {
    local log="$1" step="$2"
    echo "$log" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
steps = {s['step']: s for s in log['steps']}
if '$step' in steps:
    print(json.dumps(steps['$step']))
else:
    print('null')
"
}

# ---------------------------------------------------------------------------
# Two runs → one issue (and idempotency)
# ---------------------------------------------------------------------------

@test "file-failure-issues: two runs create one issue with both links" {
    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 1 ]
    [[ "$(gh_issue_body 1)" == *"ingest_issues"* ]]
    [[ "$(gh_issue_comment_body 1)" == *"[#5]"* ]]
    [[ "$(gh_issue_comment_body 1)" == *"[#6]"* ]]
}

@test "file-failure-issues: sweeping again over same runs does not create a second issue" {
    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    python3 "$SCRIPT" > /dev/null
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Later run updates count
# ---------------------------------------------------------------------------

@test "file-failure-issues: a later run updates the existing issue's comment" {
    local r1 r2 r3 prob1 prob2
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    r3=$(make_run 7 "https://j/7/" "2026-01-07T10:00:00Z")
    prob1=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    prob2=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2},${r3}]")

    set_problems "[$prob1]"
    python3 "$SCRIPT" > /dev/null

    set_problems "[$prob2]"
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 1 ]
    [[ "$(gh_issue_comment_body 1)" == *"Total: 3"* ]]
}

# ---------------------------------------------------------------------------
# One run → no issue (unless retried: false)
# ---------------------------------------------------------------------------

@test "file-failure-issues: one run does not create an issue" {
    local r1 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[$r1]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 0 ]
}

@test "file-failure-issues: one run with retried=false creates an issue" {
    local r1 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    prob=$(python3 -c "
import json, sys
print(json.dumps({
    'key': 'majordomo/publish_stage/stage_out_of_range',
    'job': 'majordomo', 'step': 'publish_stage', 'kind': 'stage_out_of_range',
    'retried': False,
    'runs': [json.loads(sys.argv[1])],
}))" "$r1")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Two problems → two issues, each with backlog
# ---------------------------------------------------------------------------

@test "file-failure-issues: two problems create two issues, each with backlog" {
    local r1 r2 r3 r4 p1 p2
    r1=$(make_run 1 "https://j/1/" "2026-01-05T10:00:00Z")
    r2=$(make_run 2 "https://j/2/" "2026-01-05T11:00:00Z")
    r3=$(make_run 3 "https://j/3/" "2026-01-05T12:00:00Z")
    r4=$(make_run 4 "https://j/4/" "2026-01-05T13:00:00Z")
    p1=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    p2=$(make_problem "minordomo-steps/publish_stage/push_failed" \
        "minordomo-steps" "publish_stage" "push_failed" "[${r3},${r4}]")
    set_problems "[$p1,$p2]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 2 ]
    [[ "$(gh_issue_labels 1)" == *"backlog"* ]]
    [[ "$(gh_issue_labels 2)" == *"backlog"* ]]
}

# ---------------------------------------------------------------------------
# Response missing backlog → issue is closed and error reported
# ---------------------------------------------------------------------------

@test "file-failure-issues: missing backlog label closes the issue and reports error" {
    local r1 r2 prob
    r1=$(make_run 1 "https://j/1/" "2026-01-05T10:00:00Z")
    r2=$(make_run 2 "https://j/2/" "2026-01-05T11:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    export GH_DROP_LABEL="backlog"
    run python3 "$SCRIPT"
    unset GH_DROP_LABEL

    [ "$status" -eq 1 ]
    [ "$(gh_issue_count)" -eq 1 ]
    [ "$(gh_issue_state 1)" = "closed" ]
    [[ "$output" == *"backlog"* ]]
}

# ---------------------------------------------------------------------------
# Closed as completed → refile with link to old issue
# ---------------------------------------------------------------------------

@test "file-failure-issues: problem closed as completed refiles with link to old issue" {
    # Pre-populate a closed issue for this key
    CLOSED_TIME="2026-01-04T00:00:00Z"
    setup_fake_gh "$(python3 -c "
import json
print(json.dumps({
    'minordomo': {
        'private': False,
        'issues': {
            '10': {
                'title': 'Pipeline failure: majordomo ingest_issues config_load_failed',
                'body': '<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->',
                'user': 'jenkins-flipperkid[bot]',
                'state': 'closed',
                'state_reason': 'completed',
                'closed_at': '$CLOSED_TIME',
                'html_url': 'https://github.com/wcjordan/minordomo/issues/10',
                'labels': ['pipeline-failure'],
                'comments': [],
            }
        }
    }
}))")"

    # Runs after the close time
    local r1 r2 prob
    r1=$(make_run 20 "https://j/20/" "2026-01-05T10:00:00Z")
    r2=$(make_run 21 "https://j/21/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    # A new issue was created (besides issue #10)
    [ "$(gh_state '.minordomo.issues | length')" -eq 2 ]
    # The new issue body references the old one
    local new_body
    new_body=$(gh_state '.minordomo.issues["11"].body')
    [[ "$new_body" == *"https://github.com/wcjordan/minordomo/issues/10"* ]]
}

@test "file-failure-issues: runs before close time do not count toward refile" {
    CLOSED_TIME="2026-01-06T00:00:00Z"
    setup_fake_gh "$(python3 -c "
import json
print(json.dumps({
    'minordomo': {
        'private': False,
        'issues': {
            '10': {
                'title': 'Pipeline failure: majordomo ingest_issues config_load_failed',
                'body': '<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->',
                'user': 'jenkins-flipperkid[bot]',
                'state': 'closed',
                'state_reason': 'completed',
                'closed_at': '$CLOSED_TIME',
                'html_url': 'https://github.com/wcjordan/minordomo/issues/10',
                'labels': ['pipeline-failure'],
                'comments': [],
            }
        }
    }
}))")"

    # Only one run AFTER the close
    local r1 r2 prob
    r1=$(make_run 20 "https://j/20/" "2026-01-05T10:00:00Z")  # before close
    r2=$(make_run 21 "https://j/21/" "2026-01-07T10:00:00Z")  # after close
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    # Still only 1 issue (1 post-close run < min_runs=2)
    [ "$(gh_state '.minordomo.issues | length')" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Closed as not_planned or duplicate → never file again
# ---------------------------------------------------------------------------

@test "file-failure-issues: closed as not_planned mutes the problem" {
    setup_fake_gh "$(python3 -c "
import json
print(json.dumps({
    'minordomo': {
        'private': False,
        'issues': {
            '10': {
                'title': 'Pipeline failure: majordomo ingest_issues config_load_failed',
                'body': '<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->',
                'user': 'jenkins-flipperkid[bot]',
                'state': 'closed',
                'state_reason': 'not_planned',
                'closed_at': '2026-01-04T00:00:00Z',
                'html_url': 'https://github.com/wcjordan/minordomo/issues/10',
                'labels': ['pipeline-failure'],
                'comments': [],
            }
        }
    }
}))")"

    local r1 r2 prob
    r1=$(make_run 20 "https://j/20/" "2026-01-05T10:00:00Z")
    r2=$(make_run 21 "https://j/21/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_state '.minordomo.issues | length')" -eq 1 ]
}

@test "file-failure-issues: closed as duplicate mutes the problem" {
    setup_fake_gh "$(python3 -c "
import json
print(json.dumps({
    'minordomo': {
        'private': False,
        'issues': {
            '10': {
                'title': 'Pipeline failure: majordomo ingest_issues config_load_failed',
                'body': '<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->',
                'user': 'jenkins-flipperkid[bot]',
                'state': 'closed',
                'state_reason': 'duplicate',
                'closed_at': '2026-01-04T00:00:00Z',
                'html_url': 'https://github.com/wcjordan/minordomo/issues/10',
                'labels': ['pipeline-failure'],
                'comments': [],
            }
        }
    }
}))")"

    local r1 r2 prob
    r1=$(make_run 20 "https://j/20/" "2026-01-05T10:00:00Z")
    r2=$(make_run 21 "https://j/21/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_state '.minordomo.issues | length')" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Loop guard: epic with pipeline-failure label never counted or filed
# ---------------------------------------------------------------------------

@test "file-failure-issues: runs from a pipeline-failure epic are not filed" {
    # Issue #5 in minordomo has pipeline-failure label (the epic being worked on is itself a fix)
    setup_fake_gh "$(python3 -c "
import json
print(json.dumps({
    'minordomo': {
        'private': False,
        'issues': {
            '5': {
                'title': 'Pipeline failure: old problem',
                'body': '<!-- pipeline-failure: majordomo/other/problem -->',
                'user': 'jenkins-flipperkid[bot]',
                'state': 'open',
                'labels': ['pipeline-failure'],
                'comments': [],
            }
        }
    }
}))")"

    # Two runs where the worker was on minordomo epic #5
    local r1 r2 prob
    r1=$(python3 -c "import json; print(json.dumps({'number': 10, 'url': 'https://j/10/', 'start_time': '2026-01-05T10:00:00Z', 'repo': 'minordomo', 'issue': 5}))")
    r2=$(python3 -c "import json; print(json.dumps({'number': 11, 'url': 'https://j/11/', 'start_time': '2026-01-06T10:00:00Z', 'repo': 'minordomo', 'issue': 5}))")
    prob=$(make_problem "minordomo-steps/worker_tests/worker_failed/minordomo" \
        "minordomo-steps" "worker_tests" "worker_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    # Still only 1 issue (the old pipeline-failure one), nothing new filed
    [ "$(gh_state '.minordomo.issues | length')" -eq 1 ]
}

# ---------------------------------------------------------------------------
# max_new_per_sweep limit
# ---------------------------------------------------------------------------

@test "file-failure-issues: max_new_per_sweep limits new issues and reports held-back" {
    # 4 problems all with 2 runs → only 3 should be filed (max_new_per_sweep=3)
    local probs=""
    for i in 1 2 3 4; do
        local r1 r2 prob
        r1=$(make_run $((i*10)) "https://j/$((i*10))/" "2026-01-05T10:00:00Z")
        r2=$(make_run $((i*10+1)) "https://j/$((i*10+1))/" "2026-01-06T10:00:00Z")
        prob=$(make_problem "majordomo/step${i}/kind${i}" \
            "majordomo" "step${i}" "kind${i}" "[${r1},${r2}]")
        probs="${probs:+$probs,}$prob"
    done
    set_problems "[$probs]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 3 ]
    local filed_step
    filed_step=$(parse_step "$output" "file_issues")
    echo "$filed_step" | python3 -c "
import json, sys
s = json.loads(sys.stdin.read())
assert 'held_back' in s, f'expected held_back in step: {s}'
assert len(s['held_back']) == 1, f'expected 1 held back, got {s[\"held_back\"]}'
"
}

# ---------------------------------------------------------------------------
# max_open limit
# ---------------------------------------------------------------------------

@test "file-failure-issues: no new issues when max_open open pipeline-failure issues exist" {
    # Pre-populate 10 open pipeline-failure issues
    local init_state
    init_state=$(python3 -c "
import json
issues = {}
for i in range(1, 11):
    issues[str(i)] = {
        'title': f'Pipeline failure: problem {i}',
        'body': f'<!-- pipeline-failure: job/step/kind{i} -->',
        'user': 'jenkins-flipperkid[bot]',
        'state': 'open',
        'labels': ['pipeline-failure'],
        'comments': [],
    }
print(json.dumps({'minordomo': {'private': False, 'issues': issues}}))")
    setup_fake_gh "$init_state"

    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/new/problem" "majordomo" "new" "problem" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_state '.minordomo.issues | length')" -eq 10 ]
}

# ---------------------------------------------------------------------------
# Dry run: no write calls
# ---------------------------------------------------------------------------

@test "file-failure-issues: --dry-run makes no write calls" {
    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    run python3 "$SCRIPT" --dry-run
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 0 ]
    # No PATCH/POST calls (only GET calls allowed)
    python3 -c "
import sys
with open('$GH_CALLS') as f:
    calls = f.read()
lines = [l for l in calls.strip().splitlines() if l.strip()]
for line in lines:
    assert '--method POST' not in line and '--method PATCH' not in line, \
        f'unexpected write call in dry run: {line}'
"
}

@test "file-failure-issues: MAJORDOMO_DRY_RUN=1 makes no write calls" {
    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(make_problem "majordomo/ingest_issues/config_load_failed" \
        "majordomo" "ingest_issues" "config_load_failed" "[${r1},${r2}]")
    set_problems "[$prob]"

    MAJORDOMO_DRY_RUN=1 run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 0 ]
}

# ---------------------------------------------------------------------------
# needs_input is never filed
# ---------------------------------------------------------------------------

@test "file-failure-issues: needs_input kind is never filed" {
    local r1 r2 prob
    r1=$(make_run 5 "https://j/5/" "2026-01-05T10:00:00Z")
    r2=$(make_run 6 "https://j/6/" "2026-01-06T10:00:00Z")
    prob=$(python3 -c "
import json, sys
print(json.dumps({
    'key': 'minordomo-steps/worker_needs_input/needs_input',
    'job': 'minordomo-steps', 'step': 'worker_needs_input', 'kind': 'needs_input',
    'runs': [json.loads(sys.argv[1]), json.loads(sys.argv[2])],
}))" "$r1" "$r2")
    set_problems "[$prob]"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    [ "$(gh_issue_count)" -eq 0 ]
}

# ---------------------------------------------------------------------------
# check_majordomo: Majordomo stale
# ---------------------------------------------------------------------------

@test "file-failure-issues: stale Majordomo last_finished reports error" {
    local stale_iso
    stale_iso=$(python3 -c "
from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(hours=4)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
    set_problems_with_last_finished "[]" "{\"majordomo\": \"$stale_iso\"}"

    run python3 "$SCRIPT"
    [ "$status" -eq 1 ]
    local cm_step
    cm_step=$(parse_step "$output" "check_majordomo")
    echo "$cm_step" | python3 -c "
import json, sys
s = json.loads(sys.stdin.read())
assert s['status'] == 'error', f'expected error, got {s}'
"
}

@test "file-failure-issues: check_majordomo skipped when Jenkins was unreachable" {
    set_jenkins_errors

    run python3 "$SCRIPT"
    [ "$status" -eq 1 ]
    local cm_step
    cm_step=$(parse_step "$output" "check_majordomo")
    echo "$cm_step" | python3 -c "
import json, sys
s = json.loads(sys.stdin.read())
assert s['status'] == 'skipped', f'expected skipped, got {s}'
"
}

# ---------------------------------------------------------------------------
# Output format
# ---------------------------------------------------------------------------

@test "file-failure-issues: output is valid JSON with status, steps, errors" {
    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
assert 'status' in log
assert 'steps' in log
assert 'errors' in log
assert log['status'] == 'success'
"
}

@test "file-failure-issues: exits 1 and status failure when there are errors" {
    set_jenkins_errors
    run python3 "$SCRIPT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
assert log['status'] == 'failure', f'expected failure: {log}'
assert len(log['errors']) > 0
"
}

# ---------------------------------------------------------------------------
# Warnings from failed-runs.py are copied to the read_jenkins step
# ---------------------------------------------------------------------------

@test "file-failure-issues: warnings from failed-runs appear in read_jenkins step" {
    local warnings_json
    warnings_json='[{"job":"minordomo-steps","builds":2,"first_error":"jenkins-get.sh returned 404"}]'
    set_jenkins_warnings "$warnings_json"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    local rj_step
    rj_step=$(parse_step "$output" "read_jenkins")
    echo "$rj_step" | python3 -c "
import json, sys
s = json.loads(sys.stdin.read())
assert s['status'] == 'ok', f'expected ok, got {s}'
assert 'warnings' in s, f'expected warnings in step: {s}'
assert len(s['warnings']) == 1, f'expected 1 warning: {s[\"warnings\"]}'
assert s['warnings'][0]['job'] == 'minordomo-steps', f'wrong job: {s[\"warnings\"]}'
"
}

@test "file-failure-issues: warnings-only sweep exits 0" {
    local warnings_json
    warnings_json='[{"job":"minordomo-steps","builds":1,"first_error":"jenkins-get.sh returned 404"}]'
    set_jenkins_warnings "$warnings_json"

    run python3 "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
assert log['status'] == 'success', f'expected success, got {log[\"status\"]}'
assert len(log['errors']) == 0, f'expected no errors: {log[\"errors\"]}'
"
}

# ---------------------------------------------------------------------------
# Structured errors in run log
# ---------------------------------------------------------------------------

@test "file-failure-issues: errors in run log are dicts with step, kind, message, next" {
    set_jenkins_errors

    run python3 "$SCRIPT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
for e in log['errors']:
    assert isinstance(e, dict), f'error is not a dict: {e!r}'
    for field in ('step', 'kind', 'message', 'next'):
        assert e.get(field), f'error missing {field!r}: {e}'
"
}

@test "file-failure-issues: jenkins_unreachable error is passed through with step and kind" {
    set_jenkins_errors

    run python3 "$SCRIPT"
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
errs = [e for e in log['errors'] if isinstance(e, dict) and e.get('kind') == 'jenkins_unreachable']
assert errs, f'no jenkins_unreachable error: {log[\"errors\"]}'
assert errs[0]['step'] == 'read_jenkins', f'wrong step: {errs[0]}'
"
}

# ---------------------------------------------------------------------------
# Round-trip: file-failure-issues.py log is readable by failed-runs.py
# ---------------------------------------------------------------------------

@test "round-trip: sweep run log from file-failure-issues.py classifies as jenkins_unreachable" {
    # 1. Generate a real sweep run log with a jenkins_unreachable error
    set_jenkins_errors
    local sweep_log
    sweep_log=$(python3 "$SCRIPT" || true)

    # Verify the log has a jenkins_unreachable error dict
    echo "$sweep_log" | python3 -c "
import json, sys
log = json.loads(sys.stdin.read())
errs = [e for e in log['errors'] if isinstance(e, dict) and e.get('kind') == 'jenkins_unreachable']
assert errs, f'no jenkins_unreachable error in log: {log}'
"

    # 2. Feed the log as a build description for two minordomo-sweep FAILURE builds
    local FR_TMP
    FR_TMP=$(mktemp -d)

    cat > "$FR_TMP/config.yaml" << 'EOF'
projects:
  - repo: minordomo
base_branch: main
failure_issues:
  window_days: 1
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF

    mkdir -p "$FR_TMP/responses"

    cat > "$FR_TMP/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${FR_TMP}/responses/\${key}"
if [[ -f "\$response_file" ]]; then
    cat "\$response_file"
    exit 0
fi
echo "HTTP 404: not found" >&2
exit 1
FAKE
    chmod +x "$FR_TMP/jenkins-get.sh"

    # No builds for majordomo and minordomo-steps
    for job in majordomo minordomo-steps; do
        printf '{"lastBuild":null}\n' > "$FR_TMP/responses/job_${job}_job_main_api_json"
    done

    # Two minordomo-sweep FAILURE builds with the sweep log as description
    printf '{"lastBuild":{"number":2}}\n' > "$FR_TMP/responses/job_minordomo-sweep_job_main_api_json"
    local sweep_log_file="$FR_TMP/sweep_log.txt"
    printf '%s' "$sweep_log" > "$sweep_log_file"
    for num in 1 2; do
        python3 -c "
import json
with open('${sweep_log_file}') as f:
    desc = f.read()
print(json.dumps({
    'number': ${num},
    'url': 'https://j/${num}/',
    'result': 'FAILURE',
    'timestamp': 1768024800000,
    'building': False,
    'description': desc,
    'actions': [],
}))
" > "$FR_TMP/responses/job_minordomo-sweep_job_main_${num}_api_json"
    done

    # 3. Run the real failed-runs.py with those builds
    local fr_output
    fr_output=$(
        FAILED_RUNS_CONFIG_PATH="$FR_TMP/config.yaml" \
        BASE_BRANCH="main" \
        PATH="$FR_TMP:$REPO_ROOT/shared:$PATH" \
        python3 "$REPO_ROOT/shared/failed-runs.py" --now "2026-01-10T12:00:00Z"
    ) || true

    rm -rf "$FR_TMP"

    # 4. Assert classification: minordomo-sweep/read_jenkins/jenkins_unreachable with message
    echo "$fr_output" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
probs = data['problems']
target = next((p for p in probs if 'minordomo-sweep' in p['key'] and 'jenkins_unreachable' in p['key']), None)
assert target, f'no minordomo-sweep/jenkins_unreachable problem; problems={[p[\"key\"] for p in probs]}'
assert target['step'] == 'read_jenkins', f'step={target[\"step\"]}'
assert target['kind'] == 'jenkins_unreachable', f'kind={target[\"kind\"]}'
run_msgs = [r.get('message') for r in target['runs']]
assert any(run_msgs), f'no message in runs: {target[\"runs\"]}'
"
}
