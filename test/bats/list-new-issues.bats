#!/usr/bin/env bats
# Tests for shared/list-new-issues.sh

REPO_ROOT=""
MOCKS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    # Mock ensure-gh-labels.sh to be a no-op
    cat > "$MOCKS/ensure-gh-labels.sh" << 'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

    # Default gh mock: return empty list
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo '[]'
MOCK

    chmod +x "$MOCKS/ensure-gh-labels.sh" "$MOCKS/gh"
}

teardown() {
    rm -rf "$MOCKS"
}

gh_issues() {
    local author="${1:-wcjordan}"
    local labels_json="${2:-[]}"
    cat > "$MOCKS/gh" << MOCK
#!/usr/bin/env bash
echo '[{"number":10,"title":"My Issue","url":"https://github.com/wcjordan/chalk/issues/10","author":{"login":"${author}"},"labels":${labels_json}}]'
MOCK
    chmod +x "$MOCKS/gh"
}

@test "new issue from allowed author is included in output" {
    gh_issues "wcjordan" "[]"
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"number": 10'* ]] || [[ "$output" == *'"number":10'* ]]
}

@test "pipeline-ingested issue is skipped" {
    gh_issues "wcjordan" '[{"name":"pipeline-ingested"}]'
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"skipped_ingested": 1'* ]] || [[ "$output" == *'"skipped_ingested":1'* ]]
    [[ "$output" != *'"number": 10'* ]]
    [[ "$output" != *'"number":10'* ]]
}

@test "beads-ingested issue is skipped: the epic is migrated, not planned again" {
    gh_issues "wcjordan" '[{"name":"beads-ingested"}]'
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"skipped_ingested": 1'* ]]
    [[ "$output" == *'"issues": []'* ]]
}

@test "backlog issue is skipped" {
    gh_issues "wcjordan" '[{"name":"backlog"}]'
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"skipped_label": [10]'* ]] || [[ "$output" == *'"skipped_label":[10]'* ]]
}

@test "skip issue is skipped" {
    gh_issues "wcjordan" '[{"name":"skip"}]'
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"skipped_label": [10]'* ]] || [[ "$output" == *'"skipped_label":[10]'* ]]
}

@test "issue from unknown author is skipped" {
    gh_issues "stranger" "[]"
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    [[ "$output" == *'"skipped_author": 1'* ]] || [[ "$output" == *'"skipped_author":1'* ]]
    [[ "$output" != *'"number": 10'* ]]
    [[ "$output" != *'"number":10'* ]]
}

@test "ensure-gh-labels.sh runs: pipeline label POST calls are made" {
    GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    export GH_CALLS
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "$GH_CALLS"
echo '[]'
exit 0
MOCK
    chmod +x "$MOCKS/gh"
    run "$REPO_ROOT/shared/list-new-issues.sh" chalk
    [ "$status" -eq 0 ]
    grep -q "POST" "$GH_CALLS"
    grep -q "pipeline-ingested" "$GH_CALLS"
}
