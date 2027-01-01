#!/usr/bin/env bats
# Structural tests for minordomo-steps/Jenkinsfile, shared/agent-pipeline.Jenkinsfile,
# vars/notifyFailure.groovy, and failed-runs.py integration.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    STEPS_JF="$REPO_ROOT/minordomo-steps/Jenkinsfile"
    AGENT_JF="$REPO_ROOT/shared/agent-pipeline.Jenkinsfile"
}

# ---------------------------------------------------------------------------
# Jenkinsfile structure: description must be set inside a finally block
# ---------------------------------------------------------------------------

@test "minordomo-steps/Jenkinsfile: currentBuild.description is set inside a finally block" {
    python3 - "$STEPS_JF" << 'PYEOF'
import sys, re

with open(sys.argv[1]) as f:
    lines = f.readlines()

# Find line indices of 'finally {' blocks and 'currentBuild.description =' assignments.
finally_starts = [i for i, l in enumerate(lines) if 'finally {' in l]
desc_indices   = [i for i, l in enumerate(lines) if 'currentBuild.description' in l and '=' in l]

if not finally_starts:
    sys.exit("No 'finally {' block found in Jenkinsfile")
if not desc_indices:
    sys.exit("No 'currentBuild.description =' found in Jenkinsfile")

# For each description assignment, verify it is inside a finally block by checking
# brace depth from the closest preceding finally.
for desc_idx in desc_indices:
    for finally_start in sorted(finally_starts, reverse=True):
        if finally_start >= desc_idx:
            continue
        # Count net brace depth from finally_start up to (not including) desc_idx.
        depth = 0
        for i in range(finally_start, desc_idx):
            # Ignore braces inside string literals for a simple heuristic
            stripped = re.sub(r'"[^"]*"', '""', lines[i])
            stripped = re.sub(r"'[^']*'", "''", stripped)
            depth += stripped.count('{') - stripped.count('}')
        if depth > 0:
            # This description assignment is inside the finally block
            sys.exit(0)

sys.exit("currentBuild.description is not set inside a finally block")
PYEOF
}

@test "shared/agent-pipeline.Jenkinsfile: currentBuild.description is set inside a finally block" {
    python3 - "$AGENT_JF" << 'PYEOF'
import sys, re

with open(sys.argv[1]) as f:
    lines = f.readlines()

finally_starts = [i for i, l in enumerate(lines) if 'finally {' in l]
desc_indices   = [i for i, l in enumerate(lines) if 'currentBuild.description' in l and '=' in l]

if not finally_starts:
    sys.exit("No 'finally {' block found in Jenkinsfile")
if not desc_indices:
    sys.exit("No 'currentBuild.description =' found in Jenkinsfile")

for desc_idx in desc_indices:
    for finally_start in sorted(finally_starts, reverse=True):
        if finally_start >= desc_idx:
            continue
        depth = 0
        for i in range(finally_start, desc_idx):
            stripped = re.sub(r'"[^"]*"', '""', lines[i])
            stripped = re.sub(r"'[^']*'", "''", stripped)
            depth += stripped.count('{') - stripped.count('}')
        if depth > 0:
            sys.exit(0)

sys.exit("currentBuild.description is not set inside a finally block")
PYEOF
}

@test "vars/notifyFailure.groovy: build URL is included with and without a description" {
    python3 - "$REPO_ROOT/vars/notifyFailure.groovy" << 'PYEOF'
import sys, re

with open(sys.argv[1]) as f:
    content = f.read()

# Find the line that assigns 'body'
body_lines = [l.strip() for l in content.splitlines() if 'def body' in l and 'BUILD_URL' in l]
if not body_lines:
    sys.exit("BUILD_URL not found in body assignment in notifyFailure.groovy")

# Ensure BUILD_URL is not only in the ternary alternative (i.e., not just when no description).
# After the fix, body is built by concatenation so BUILD_URL appears unconditionally.
for line in body_lines:
    # The fixed form uses + for concatenation; BUILD_URL must not be only in the ?: alternative.
    # Check: if the line has ?: and BUILD_URL only appears after ?:, fail.
    if '?:' in line:
        before_ternary, after_ternary = line.split('?:', 1)
        if 'BUILD_URL' not in before_ternary and '+' not in after_ternary:
            sys.exit(f"BUILD_URL appears only in ternary alternative: {line}")
    if '+' not in line and '?:' in line and 'BUILD_URL' in line:
        sys.exit(f"BUILD_URL is only in fallback, not always included: {line}")

print("OK: BUILD_URL is included unconditionally in the failure email body")
PYEOF
}

# ---------------------------------------------------------------------------
# Integration test: failed-runs.py classifies structured errors from each failure path
# ---------------------------------------------------------------------------

@test "minordomo-steps/Jenkinsfile: calls handle-worker-exit.py on claude failure" {
    grep -q "handle-worker-exit.py" "$STEPS_JF"
}

@test "shared/agent-pipeline.Jenkinsfile: calls handle-worker-exit.py --manual on claude failure" {
    grep -q "handle-worker-exit.py.*--manual\|--manual.*handle-worker-exit.py" "$AGENT_JF"
}

@test "minordomo-steps/Jenkinsfile: does not pass --manual to handle-worker-exit.py" {
    python3 - "$STEPS_JF" << 'PYEOF'
import sys, re

with open(sys.argv[1]) as f:
    content = f.read()

lines_with_exit = [l for l in content.splitlines() if 'handle-worker-exit.py' in l]
if not lines_with_exit:
    sys.exit("handle-worker-exit.py not found in minordomo-steps/Jenkinsfile")
for line in lines_with_exit:
    if '--manual' in line:
        sys.exit(f"--manual found in minordomo-steps/Jenkinsfile handle-worker-exit.py call: {line}")
print("OK: handle-worker-exit.py called without --manual")
PYEOF
}

@test "failed-runs: setup failure classified as setup_workspace/setup_failed" {
    TMP_DIR="$BATS_TEST_TMPDIR"
    mkdir -p "$TMP_DIR/responses"

    # Minimal config
    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FAILED_RUNS_CONFIG_PATH="$TMP_DIR/config.yaml"

    NOW="2026-01-10T12:00:00Z"
    TS="1767621600000"  # 2026-01-05T14:00:00Z — within 7-day window

    # Build a description that write-job-error.sh would produce for a failed setup
    SETUP_DESC='{"status":"failure","errors":[{"step":"setup_workspace","kind":"setup_failed","message":"bootstrap failed","next":"check the build log","retried":false}]}'

    # Fake jenkins-get.sh: returns files by path key (tree parameter ignored)
    cat > "$TMP_DIR/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${TMP_DIR}/responses/\${key}"
[[ -f "\$response_file" ]] && cat "\$response_file" && exit 0
echo "ERROR: Jenkins GET returned HTTP 404 for path '\${path}'" >&2; exit 1
FAKE
    chmod +x "$TMP_DIR/jenkins-get.sh"
    export PATH="$TMP_DIR:$PATH"

    # Set up build list and detail for minordomo-steps
    printf '{"lastBuild":{"number":1}}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_api_json"
    for job in majordomo minordomo-sweep; do
        printf '{"lastBuild":null}\n' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
    done
    python3 -c "import json,sys; print(json.dumps({'number':1,'url':'https://j/1/','result':'FAILURE','timestamp':int(sys.argv[1]),'building':False,'description': sys.argv[2], 'actions': []}))" \
        "$TS" "$SETUP_DESC" > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_api_json"
    # wfapi not needed since we have a structured error
    printf '{"stages":[{"name":"Worker"}]}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_wfapi_describe"

    run python3 "$REPO_ROOT/shared/failed-runs.py" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
probs = data['problems']
keys = [p['key'] for p in probs]
assert any('setup_workspace' in k and 'setup_failed' in k for k in keys), f'Expected setup_workspace/setup_failed in {keys}'
assert not any('unknown' in k for k in keys), f'Found unknown in {keys}'
"
}

@test "failed-runs: non-zero claude exit classified as run_worker/claude_exit_nonzero" {
    TMP_DIR="$BATS_TEST_TMPDIR"
    mkdir -p "$TMP_DIR/responses"

    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FAILED_RUNS_CONFIG_PATH="$TMP_DIR/config.yaml"

    NOW="2026-01-10T12:00:00Z"
    TS="1767621600000"  # 2026-01-05T14:00:00Z — within 7-day window

    # Description from write-worker-exit-error.sh for a non-zero claude exit
    WORKER_DESC='{"epic_key":"minordomo-test-1","stage_num":"1","status":"failure","steps":[{"step":"run_worker","status":"error","message":"claude exited 1 without a run log"}],"errors":[{"step":"run_worker","kind":"claude_exit_nonzero","message":"claude exited 1 without a run log","next":"retried on the next run"}]}'

    cat > "$TMP_DIR/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${TMP_DIR}/responses/\${key}"
[[ -f "\$response_file" ]] && cat "\$response_file" && exit 0
echo "ERROR: Jenkins GET returned HTTP 404 for path '\${path}'" >&2; exit 1
FAKE
    chmod +x "$TMP_DIR/jenkins-get.sh"
    export PATH="$TMP_DIR:$PATH"

    printf '{"lastBuild":{"number":1}}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_api_json"
    for job in majordomo minordomo-sweep; do
        printf '{"lastBuild":null}\n' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
    done
    python3 -c "import json,sys; print(json.dumps({'number':1,'url':'https://j/1/','result':'FAILURE','timestamp':int(sys.argv[1]),'building':False,'description': sys.argv[2], 'actions': []}))" \
        "$TS" "$WORKER_DESC" > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_api_json"
    printf '{"stages":[{"name":"Worker"}]}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_wfapi_describe"

    run python3 "$REPO_ROOT/shared/failed-runs.py" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
probs = data['problems']
keys = [p['key'] for p in probs]
assert any('run_worker' in k and 'claude_exit_nonzero' in k for k in keys), f'Expected run_worker/claude_exit_nonzero in {keys}'
assert not any('unknown' in k for k in keys), f'Found unknown in {keys}'
"
}

@test "failed-runs: failed publish classified as publish_stage error, not unknown/failed" {
    TMP_DIR="$BATS_TEST_TMPDIR"
    mkdir -p "$TMP_DIR/responses"

    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FAILED_RUNS_CONFIG_PATH="$TMP_DIR/config.yaml"

    NOW="2026-01-10T12:00:00Z"
    TS="1767621600000"  # 2026-01-05T14:00:00Z — within 7-day window

    # Description from publish-stage.sh for a failed publish
    PUBLISH_DESC='{"epic_key":"minordomo-test-1","stage_num":"1","status":"failure","steps":[{"step":"publish_stage","status":"error","message":"push failed"}],"errors":[{"step":"publish_stage","kind":"push_failed","message":"push failed","next":"retried on the next run"}]}'

    cat > "$TMP_DIR/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${TMP_DIR}/responses/\${key}"
[[ -f "\$response_file" ]] && cat "\$response_file" && exit 0
echo "ERROR: Jenkins GET returned HTTP 404 for path '\${path}'" >&2; exit 1
FAKE
    chmod +x "$TMP_DIR/jenkins-get.sh"
    export PATH="$TMP_DIR:$PATH"

    printf '{"lastBuild":{"number":1}}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_api_json"
    for job in majordomo minordomo-sweep; do
        printf '{"lastBuild":null}\n' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
    done
    python3 -c "import json,sys; print(json.dumps({'number':1,'url':'https://j/1/','result':'FAILURE','timestamp':int(sys.argv[1]),'building':False,'description': sys.argv[2], 'actions': []}))" \
        "$TS" "$PUBLISH_DESC" > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_api_json"
    printf '{"stages":[{"name":"Worker"}]}\n' \
        > "$TMP_DIR/responses/job_minordomo-steps_job_main_1_wfapi_describe"

    run python3 "$REPO_ROOT/shared/failed-runs.py" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
probs = data['problems']
keys = [p['key'] for p in probs]
assert any('publish_stage' in k for k in keys), f'Expected publish_stage in {keys}: {probs}'
assert not any('unknown' in k for k in keys), f'Found unknown in {keys}'
"
}

@test "failed-runs: sweep setup failure classified as minordomo-sweep/setup/job_failed" {
    TMP_DIR="$BATS_TEST_TMPDIR"
    mkdir -p "$TMP_DIR/responses"

    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
base_branch: main
failure_issues:
  window_days: 7
  min_runs: 2
  max_new_per_sweep: 3
  max_open: 10
EOF
    export FAILED_RUNS_CONFIG_PATH="$TMP_DIR/config.yaml"

    NOW="2026-01-10T12:00:00Z"
    TS="1767621600000"  # 2026-01-05T14:00:00Z — within 7-day window

    # Description that write-job-error.sh produces for a sweep setup failure (setup/job_failed)
    SWEEP_SETUP_DESC='{"status":"failure","errors":[{"step":"setup","kind":"job_failed","message":"setup failed","next":"check the build log","retried":false}]}'

    cat > "$TMP_DIR/jenkins-get.sh" << FAKE
#!/usr/bin/env bash
path="\$1"
key="\${path//\//_}"
response_file="${TMP_DIR}/responses/\${key}"
[[ -f "\$response_file" ]] && cat "\$response_file" && exit 0
echo "ERROR: Jenkins GET returned HTTP 404 for path '\${path}'" >&2; exit 1
FAKE
    chmod +x "$TMP_DIR/jenkins-get.sh"
    export PATH="$TMP_DIR:$PATH"

    for job in minordomo-steps majordomo; do
        printf '{"lastBuild":null}\n' > "$TMP_DIR/responses/job_${job}_job_main_api_json"
    done
    printf '{"lastBuild":{"number":1}}\n' \
        > "$TMP_DIR/responses/job_minordomo-sweep_job_main_api_json"
    python3 -c "import json,sys; print(json.dumps({'number':1,'url':'https://j/1/','result':'FAILURE','timestamp':int(sys.argv[1]),'building':False,'description': sys.argv[2], 'actions': []}))" \
        "$TS" "$SWEEP_SETUP_DESC" > "$TMP_DIR/responses/job_minordomo-sweep_job_main_1_api_json"

    run python3 "$REPO_ROOT/shared/failed-runs.py" --now "$NOW"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read())
probs = data['problems']
keys = [p['key'] for p in probs]
assert any('setup' in k and 'job_failed' in k for k in keys), f'Expected setup/job_failed in {keys}'
assert not any('unknown' in k for k in keys), f'Found unknown in {keys}'
"
}
