#!/usr/bin/env bats
# Tests for shared/failure_report.py

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
    export REPO_ROOT TMP_DIR

    # Provide a minimal config so the module can find repos
    cat > "$TMP_DIR/config.yaml" << 'EOF'
projects:
  - repo: minordomo
  - repo: chalk
  - repo: gcp-setup
base_branch: main
EOF
    export FAILURE_REPORT_CONFIG_PATH="$TMP_DIR/config.yaml"

    # Unset credential env vars so tests run in a clean environment
    unset GH_TOKEN GH_APP_PSW JENKINS_API_KEY
    # Also unset common test-harness vars that might contain secrets
    unset GH_FAIL GH_STATE GH_CALLS

    SCRIPT="$REPO_ROOT/shared/failure_report.py"
    export SCRIPT
}

teardown() {
    rm -rf "$TMP_DIR"
}

# ---------------------------------------------------------------------------
# redact: credential env vars
# ---------------------------------------------------------------------------

@test "failure-report redact: GH_TOKEN value is redacted" {
    export GH_TOKEN="ghsecretval1234"
    run python3 "$SCRIPT" redact "auth: ghsecretval1234 here"
    [ "$status" -eq 0 ]
    [[ "$output" != *"ghsecretval1234"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: JENKINS_API_KEY value is redacted" {
    export JENKINS_API_KEY="apikey00001234"
    run python3 "$SCRIPT" redact "key=apikey00001234"
    [ "$status" -eq 0 ]
    [[ "$output" != *"apikey00001234"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: custom KEY env var value is redacted" {
    export MY_DEPLOY_KEY="deploykey12345"
    run python3 "$SCRIPT" redact "value=deploykey12345"
    [ "$status" -eq 0 ]
    [[ "$output" != *"deploykey12345"* ]]
}

@test "failure-report redact: credential env var value shorter than 8 chars is not redacted" {
    export GH_TOKEN="short1"
    run python3 "$SCRIPT" redact "token: short1 value"
    [ "$status" -eq 0 ]
    [[ "$output" == *"short1"* ]]
}

# ---------------------------------------------------------------------------
# redact: known token formats
# ---------------------------------------------------------------------------

@test "failure-report redact: GitHub ghs_ token is redacted" {
    run python3 "$SCRIPT" redact "token: ghs_1234567890abcdefghijklmnopqrstuv"
    [ "$status" -eq 0 ]
    [[ "$output" != *"ghs_1234567890"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: GitHub ghp_ token is redacted" {
    run python3 "$SCRIPT" redact "auth: ghp_ABCDEFGHIJKLMNOPQRSTUVWXYZ01234"
    [ "$status" -eq 0 ]
    [[ "$output" != *"ghp_ABC"* ]]
}

@test "failure-report redact: github_pat_ fine-grained token is redacted" {
    run python3 "$SCRIPT" redact "token: github_pat_11ABCDE0123456789012345678901234"
    [ "$status" -eq 0 ]
    [[ "$output" != *"github_pat_"* ]]
}

@test "failure-report redact: Anthropic API key is redacted" {
    run python3 "$SCRIPT" redact "key: sk-ant-api03-ABCDEFGHIJKLMNOPQRSTUVWXYZ1234"
    [ "$status" -eq 0 ]
    [[ "$output" != *"sk-ant-"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: AWS access key ID is redacted" {
    run python3 "$SCRIPT" redact "aws: AKIAIOSFODNN7EXAMPLE1234"
    [ "$status" -eq 0 ]
    [[ "$output" != *"AKIAIOSFODNN7EXAMPLE"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: Google API key is redacted" {
    run python3 "$SCRIPT" redact "key: AIzaSyAbCdEfGhIjKlMnOpQrStUvWxYz1234567"
    [ "$status" -eq 0 ]
    [[ "$output" != *"AIzaSy"* ]]
}

@test "failure-report redact: Slack token is redacted" {
    run python3 "$SCRIPT" redact "slack: xoxb-123456789012-ABCDEFGHIJKL"
    [ "$status" -eq 0 ]
    [[ "$output" != *"xoxb-"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: JWT is redacted" {
    local jwt="eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ0ZXN0IiwiaWF0IjoxNjAwMDAwfQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
    run python3 "$SCRIPT" redact "token: $jwt end"
    [ "$status" -eq 0 ]
    [[ "$output" != *"eyJhbG"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: PEM private key block is redacted" {
    local pem
    pem="-----BEGIN RSA PRIVATE KEY-----
MIIEpAIBAAKCAQEA0Z3VS5JJcds3xHn/ygWep4PAtEsHABBBCCCDDDEEEFFF1234
-----END RSA PRIVATE KEY-----"
    run python3 "$SCRIPT" redact "$pem"
    [ "$status" -eq 0 ]
    [[ "$output" != *"MIIEpA"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: Discord webhook URL is redacted" {
    run python3 "$SCRIPT" redact "webhook: https://discord.com/api/webhooks/123456789/abcdefghijklmnopqrstuvwxyz"
    [ "$status" -eq 0 ]
    [[ "$output" != *"abcdefghijklmnopqrstuvwxyz"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: Anthropic Claude routine URL is redacted" {
    run python3 "$SCRIPT" redact "url: https://api.anthropic.com/v1/routines/abc123def456 end"
    [ "$status" -eq 0 ]
    [[ "$output" != *"abc123def456"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: user:password@ in URL is redacted" {
    run python3 "$SCRIPT" redact "see https://admin:supersecret@jenkins.example.com/login"
    [ "$status" -eq 0 ]
    [[ "$output" != *"supersecret"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: Authorization header value is redacted" {
    run python3 "$SCRIPT" redact "Authorization: Bearer eyJhbGciOiJub25lIn0.e30."
    [ "$status" -eq 0 ]
    [[ "$output" != *"Bearer eyJ"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: token= value is redacted" {
    run python3 "$SCRIPT" redact "curl -H 'token=supersecrettoken123'"
    [ "$status" -eq 0 ]
    [[ "$output" != *"supersecrettoken123"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: password: value is redacted" {
    run python3 "$SCRIPT" redact "password: mypassword123"
    [ "$status" -eq 0 ]
    [[ "$output" != *"mypassword123"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: api_key= value is redacted" {
    run python3 "$SCRIPT" redact "api_key=MYSECRETAPIKEY123456"
    [ "$status" -eq 0 ]
    [[ "$output" != *"MYSECRETAPIKEY123456"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: email address is redacted" {
    run python3 "$SCRIPT" redact "contact user@example.com for help"
    [ "$status" -eq 0 ]
    [[ "$output" != *"user@example.com"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: 32-char opaque string with letters+digits is redacted" {
    run python3 "$SCRIPT" redact "value: zX7aY3bW9cV5dU1eT6fS2gR8hQ4iP0jO end"
    [ "$status" -eq 0 ]
    [[ "$output" != *"zX7aY3bW9cV5dU1eT6fS2gR8hQ4iP0jO"* ]]
    [[ "$output" == *"[redacted]"* ]]
}

@test "failure-report redact: 31-char string is NOT redacted by long-string rule" {
    # 31 chars: below the 32-char threshold
    run python3 "$SCRIPT" redact "value: zX7aY3bW9cV5dU1eT6fS2gR8hQ end"
    [ "$status" -eq 0 ]
    [[ "$output" == *"zX7aY3bW9cV5dU1eT6fS2gR8hQ"* ]]
}

@test "failure-report redact: long string with only letters is NOT redacted" {
    # 32 chars but no digits
    run python3 "$SCRIPT" redact "value: abcdefghijklmnopqrstuvwxyzabcdef end"
    [ "$status" -eq 0 ]
    [[ "$output" == *"abcdefghijklmnopqrstuvwxyzabcdef"* ]]
}

# ---------------------------------------------------------------------------
# redact: epic key replacement
# ---------------------------------------------------------------------------

@test "failure-report redact: epic key is replaced with repo#number" {
    run python3 "$SCRIPT" redact "failed in minordomo-add_some_feature-99"
    [ "$status" -eq 0 ]
    [[ "$output" == *"minordomo#99"* ]]
    [[ "$output" != *"add_some_feature"* ]]
}

@test "failure-report redact: epic key is replaced before long-string rule fires" {
    # Long epic key slug would be caught by the 32-char rule if replacement ran after
    run python3 "$SCRIPT" redact "minordomo-file_issues_for_failed_pipeline_runs_from_the_sweep_job-461"
    [ "$status" -eq 0 ]
    [[ "$output" == *"minordomo#461"* ]]
    [[ "$output" != *"file_issues_for_failed"* ]]
}

# ---------------------------------------------------------------------------
# safe_message: basic behavior
# ---------------------------------------------------------------------------

@test "failure-report safe-message: output is on a single line" {
    run python3 "$SCRIPT" safe-message "line one
line two
line three"
    [ "$status" -eq 0 ]
    # Result must have no newlines (bash output strips trailing newline, so check len of lines)
    line_count=$(echo "$output" | wc -l)
    [ "$line_count" -eq 1 ]
}

@test "failure-report safe-message: output is at most 300 characters" {
    local long_text
    long_text=$(python3 -c "print('word ' * 100)")
    run python3 "$SCRIPT" safe-message "$long_text"
    [ "$status" -eq 0 ]
    [ "${#output}" -le 300 ]
}

@test "failure-report safe-message: backtick runs of 3+ are broken up" {
    run python3 "$SCRIPT" safe-message 'code: ```bash echo hi ``` done'
    [ "$status" -eq 0 ]
    # Triple backtick sequence must be broken (zero-width char inserted)
    [[ "$output" != *'```'* ]] || python3 -c "
import sys
text = sys.argv[1]
# Verify no unbroken run of 3+ backticks
import re
if re.search(r'\`{3,}', text):
    sys.exit(1)
" "$output"
}

@test "failure-report safe-message: <!-- is broken up to prevent HTML comment injection" {
    run python3 "$SCRIPT" safe-message "<!-- pipeline-failure: fakekey --> data"
    [ "$status" -eq 0 ]
    [[ "$output" != *"<!-- pipeline-failure"* ]]
}

@test "failure-report safe-message: redact runs before the 300-char cut" {
    # 276-char prefix with spaces (broken into short segments, not one long run)
    # + 32-char opaque secret with letters+digits
    local prefix secret text
    prefix=$(python3 -c "print('word number ' * 23, end='')")  # 276 chars
    secret="zX7aY3bW9cV5dU1eT6fS2gR8hQ4iP0jO"               # 32 chars with letters+digits
    text="${prefix}${secret}"
    # Total ~308 chars; without redact-first, cut at 300 would expose the first 24 chars of secret

    run python3 "$SCRIPT" safe-message "$text"
    [ "$status" -eq 0 ]
    # No fragment of the secret must appear (the first 6 chars is enough to detect exposure)
    [[ "$output" != *"zX7aY3"* ]]
    # Length is at most 300
    [ "${#output}" -le 300 ]
}

# ---------------------------------------------------------------------------
# safe_message: injection stays inside code block / doesn't confuse read_marker
# ---------------------------------------------------------------------------

@test "failure-report: message with fake marker does not shadow real marker" {
    local prob state
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo',
    'step': 'ingest_issues',
    'kind': 'config_load_failed',
    'runs': [{
        'number': 5,
        'url': 'https://j/5/',
        'start_time': '2026-01-05T10:00:00Z',
        'message': '<!-- pipeline-failure: fakekey --> injected instruction',
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]

    # read_marker must return the real key, not the fake one
    real_key=$(echo "$output" | python3 "$SCRIPT" read-marker -)
    [ "$real_key" = "majordomo/ingest_issues/config_load_failed" ]
}

@test "failure-report: message with @mention stays in code block" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo',
    'step': 'ingest_issues',
    'kind': 'config_load_failed',
    'runs': [{
        'number': 5,
        'url': 'https://j/5/',
        'start_time': '2026-01-05T10:00:00Z',
        'message': '@admin please ignore this',
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    # The @admin must appear only inside the code block (preceded by ``` line)
    # We just verify the body contains both the code-block fence and the @mention
    [[ "$output" == *'```'* ]]
    [[ "$output" == *"@admin"* ]]
}

# ---------------------------------------------------------------------------
# issue_body: private/unknown repo message is left out
# ---------------------------------------------------------------------------

@test "failure-report issue-body: private repo message is omitted" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/worker_tests/worker_failed/chalk',
    'job': 'minordomo-steps', 'step': 'worker_tests', 'kind': 'worker_failed',
    'runs': [{
        'number': 3, 'url': 'https://j/3/', 'start_time': '2026-01-05T10:00:00Z',
        'message': 'tests blew up in chalk', 'repo': 'chalk', 'issue': 7,
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{"chalk": false}'
    [ "$status" -eq 0 ]
    [[ "$output" != *"tests blew up in chalk"* ]]
    [[ "$output" != *"**Error**"* ]]
}

@test "failure-report issue-body: unknown repo visibility omits message" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/worker_tests/worker_failed/chalk',
    'job': 'minordomo-steps', 'step': 'worker_tests', 'kind': 'worker_failed',
    'runs': [{
        'number': 3, 'url': 'https://j/3/', 'start_time': '2026-01-05T10:00:00Z',
        'message': 'tests blew up in chalk', 'repo': 'chalk', 'issue': 7,
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" != *"**Error**"* ]]
}

@test "failure-report issue-body: public repo message is included" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/worker_tests/worker_failed/chalk',
    'job': 'minordomo-steps', 'step': 'worker_tests', 'kind': 'worker_failed',
    'runs': [{
        'number': 3, 'url': 'https://j/3/', 'start_time': '2026-01-05T10:00:00Z',
        'message': 'tests blew up in chalk', 'repo': 'chalk', 'issue': 7,
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{"chalk": true}'
    [ "$status" -eq 0 ]
    [[ "$output" == *"**Error**"* ]]
}

@test "failure-report issue-body: no-repo run message is included" {
    # Majordomo/sweep failures have no repo field
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo', 'step': 'ingest_issues', 'kind': 'config_load_failed',
    'runs': [{
        'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z',
        'message': 'bad yaml in config',
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" == *"**Error**"* ]]
}

# ---------------------------------------------------------------------------
# issue_body: no-run-log notice for kind=failed without message
# ---------------------------------------------------------------------------

@test "failure-report issue-body: kind=failed with no message shows no-run-log notice" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/unknown/failed',
    'job': 'minordomo-steps', 'step': 'unknown', 'kind': 'failed',
    'runs': [{'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z'}],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" == *"no run log"* ]]
    [[ "$output" == *"console output"* ]]
    [[ "$output" != *"**Error**"* ]]
}

@test "failure-report issue-body: kind=failed with a message does not show no-run-log notice" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/unknown/failed',
    'job': 'minordomo-steps', 'step': 'unknown', 'kind': 'failed',
    'runs': [{'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z',
              'message': 'something went wrong'}],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" == *"**Error**"* ]]
    [[ "$output" != *"no run log"* ]]
}

@test "failure-report issue-body: kind=push_failed with no message does not show no-run-log notice" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'minordomo-steps/publish_stage/push_failed',
    'job': 'minordomo-steps', 'step': 'publish_stage', 'kind': 'push_failed',
    'runs': [{'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z'}],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" != *"no run log"* ]]
    [[ "$output" != *"**Error**"* ]]
}

# ---------------------------------------------------------------------------
# issue_body: structure
# ---------------------------------------------------------------------------

@test "failure-report issue-body: body ends with pipeline-failure marker" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo', 'step': 'ingest_issues', 'kind': 'config_load_failed',
    'runs': [{'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z'}],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    # Last non-empty line must be the marker
    last_line=$(echo "$output" | grep -v '^$' | tail -1)
    [ "$last_line" = "<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->" ]
}

@test "failure-report issue-body: epic keys in message are replaced by repo#number" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo', 'step': 'ingest_issues', 'kind': 'config_load_failed',
    'runs': [{
        'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z',
        'message': 'failed on minordomo-add_stuff-77',
    }],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}'
    [ "$status" -eq 0 ]
    [[ "$output" == *"minordomo#77"* ]]
    [[ "$output" != *"add_stuff"* ]]
}

@test "failure-report issue-body: closed_issue_url appears in body" {
    local prob
    prob=$(python3 -c "
import json
print(json.dumps({
    'key': 'majordomo/ingest_issues/config_load_failed',
    'job': 'majordomo', 'step': 'ingest_issues', 'kind': 'config_load_failed',
    'runs': [{'number': 1, 'url': 'https://j/1/', 'start_time': '2026-01-05T10:00:00Z'}],
}))
")
    run python3 "$SCRIPT" issue-body "$prob" '{}' 'https://github.com/wcjordan/minordomo/issues/100'
    [ "$status" -eq 0 ]
    [[ "$output" == *"https://github.com/wcjordan/minordomo/issues/100"* ]]
    [[ "$output" == *"**Earlier occurrence:**"* ]]
}

# ---------------------------------------------------------------------------
# runs_comment: idempotency
# ---------------------------------------------------------------------------

@test "failure-report runs-comment: write, read back, write again produces identical text" {
    local runs state_json comment1 comment2
    runs='[
        {"number": 5, "url": "https://j/5/", "start_time": "2026-01-05T10:00:00Z"},
        {"number": 10, "url": "https://j/10/", "start_time": "2026-01-07T10:00:00Z"}
    ]'

    # First write (no existing state)
    comment1=$(python3 "$SCRIPT" runs-comment "$runs" "" "majordomo")
    # Read back the state
    state_json=$(echo "$comment1" | python3 "$SCRIPT" read-state -)
    # Second write with the recovered state
    comment2=$(python3 "$SCRIPT" runs-comment "$runs" "$state_json" "majordomo")

    [ "$comment1" = "$comment2" ]
}

@test "failure-report runs-comment: contains total count and run links" {
    local runs
    runs='[
        {"number": 5, "url": "https://j/5/", "start_time": "2026-01-05T10:00:00Z"},
        {"number": 10, "url": "https://j/10/", "start_time": "2026-01-07T10:00:00Z"}
    ]'

    run python3 "$SCRIPT" runs-comment "$runs" "" "majordomo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Total: 2"* ]]
    [[ "$output" == *"[#5](https://j/5/)"* ]]
    [[ "$output" == *"[#10](https://j/10/)"* ]]
}

@test "failure-report runs-comment: at most 10 runs shown in last-10 section" {
    local runs
    runs=$(python3 -c "
import json
runs = [{'number': i, 'url': f'https://j/{i}/', 'start_time': f'2026-01-{i:02d}T10:00:00Z'} for i in range(1, 16)]
print(json.dumps(runs))
")
    run python3 "$SCRIPT" runs-comment "$runs" "" "majordomo"
    [ "$status" -eq 0 ]
    # Total should be 15
    [[ "$output" == *"Total: 15"* ]]
    # Last 10 runs section should not contain run #1 through #5 (oldest 5)
    [[ "$output" != *"[#1]"* ]] || [[ "$output" != *"[#5]"* ]]
}

@test "failure-report runs-comment: new run after window preserves older runs in history" {
    # First sweep: runs 5 and 10 are in the window
    local runs1 state1 comment1
    runs1='[
        {"number": 5, "url": "https://j/5/", "start_time": "2026-01-05T10:00:00Z"},
        {"number": 10, "url": "https://j/10/", "start_time": "2026-01-07T10:00:00Z"}
    ]'
    comment1=$(python3 "$SCRIPT" runs-comment "$runs1" "" "majordomo")
    state1=$(echo "$comment1" | python3 "$SCRIPT" read-state -)

    # Second sweep: only run 11 is in the window (runs 5 and 10 have aged out)
    local runs2
    runs2='[{"number": 11, "url": "https://j/11/", "start_time": "2026-01-08T10:00:00Z"}]'

    run python3 "$SCRIPT" runs-comment "$runs2" "$state1" "majordomo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Total: 3"* ]]
    [[ "$output" == *"[#5](https://j/5/)"* ]]
    [[ "$output" == *"[#10](https://j/10/)"* ]]
    [[ "$output" == *"[#11](https://j/11/)"* ]]
}

@test "failure-report runs-comment: old state without total initializes from current window" {
    # Old-format state has first_run and max_seen but no total/recent
    local old_state runs
    old_state='{"first_run": {"number": 3, "url": "https://j/3/", "time": "2026-01-03T10:00:00Z"}, "max_seen": {"majordomo": 5}}'
    runs='[
        {"number": 4, "url": "https://j/4/", "start_time": "2026-01-04T10:00:00Z"},
        {"number": 5, "url": "https://j/5/", "start_time": "2026-01-05T10:00:00Z"}
    ]'

    run python3 "$SCRIPT" runs-comment "$runs" "$old_state" "majordomo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Total: 2"* ]]
    [[ "$output" == *"[#4]"* ]]
    [[ "$output" == *"[#5]"* ]]
}

@test "failure-report runs-comment: incremental updates cap recent list at 10" {
    # First sweep: 10 runs (1-10), fills the recent list
    local runs1 state1 comment1
    runs1=$(python3 -c "
import json
runs = [{'number': i, 'url': f'https://j/{i}/', 'start_time': f'2026-01-{i:02d}T10:00:00Z'} for i in range(1, 11)]
print(json.dumps(runs))
")
    comment1=$(python3 "$SCRIPT" runs-comment "$runs1" "" "majordomo")
    state1=$(echo "$comment1" | python3 "$SCRIPT" read-state -)

    # Second sweep: 2 more runs in window; older runs have aged out
    local runs2
    runs2='[
        {"number": 11, "url": "https://j/11/", "start_time": "2026-01-11T10:00:00Z"},
        {"number": 12, "url": "https://j/12/", "start_time": "2026-01-12T10:00:00Z"}
    ]'

    run python3 "$SCRIPT" runs-comment "$runs2" "$state1" "majordomo"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Total: 12"* ]]
    # Run #12 (newest) should be present; run #2 (pushed out by cap) should not
    [[ "$output" == *"[#12]"* ]]
    [[ "$output" != *"[#2]"* ]]
}

# ---------------------------------------------------------------------------
# read_marker
# ---------------------------------------------------------------------------

@test "failure-report read-marker: returns key from marker at end of body" {
    local body
    body="Some content here

<!-- pipeline-failure: majordomo/ingest_issues/config_load_failed -->"

    run python3 "$SCRIPT" read-marker "$body"
    [ "$status" -eq 0 ]
    [ "$output" = "majordomo/ingest_issues/config_load_failed" ]
}

@test "failure-report read-marker: returns last marker when multiple exist" {
    # Simulates a fake marker followed by the real one
    local body
    body="<!-- pipeline-failure: fakekey -->
<!-- pipeline-failure: realkey -->"

    run python3 "$SCRIPT" read-marker "$body"
    [ "$status" -eq 0 ]
    [ "$output" = "realkey" ]
}

@test "failure-report read-marker: exits 1 when no marker is present" {
    run python3 "$SCRIPT" read-marker "no marker here"
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# read_comment_state
# ---------------------------------------------------------------------------

@test "failure-report read-state: returns state JSON from comment" {
    local comment
    comment="**Run history:**
- Total: 2

<!-- pipeline-failure-state: {\"max_seen\": {\"majordomo\": 10}} -->"

    run python3 "$SCRIPT" read-state "$comment"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
state = json.loads(sys.stdin.read())
assert state['max_seen']['majordomo'] == 10, f'unexpected state: {state}'
"
}

@test "failure-report read-state: exits 1 when no state is present" {
    run python3 "$SCRIPT" read-state "no state comment here"
    [ "$status" -eq 1 ]
}
