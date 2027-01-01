#!/usr/bin/env bats
# Tests for shared/sweep-stale-tasks.sh

REPO_ROOT=""
MOCKS=""
SCRIPT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/sweep-stale-tasks.sh"
    export REPO_ROOT SCRIPT

    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export MOCKS PATH="$MOCKS:$PATH"
}

# ===========================================================================
# GH-issue stale sweep tests
# ===========================================================================
#
# Helpers used in GH sweep tests:
#   - gh mock handles all API calls across sweep + gh-checklist.sh + gh-verify-trusted-edit.sh
#   - gh-epic-key.sh runs as a real script (pure bash, no gh calls)
#   - Issue: minordomo#99, title "Test epic" → epic key: minordomo-test_epic-99

_gh_mock_body() {
    # $1: timeline age comment ("stale" or "fresh")
    # $2: commit message to return for commits endpoint (empty for not-pushed)
    # $3: (optional) "commits_fail" to simulate GitHub read failure for commits
    local age_comment="$1"
    local commit_msg="$2"
    local commits_mode="${3:-}"

    if [ "$age_comment" = "stale" ]; then
        local labeled_ts="2020-01-01T00:00:00Z"
    else
        # 1 hour ago
        local labeled_ts
        labeled_ts=$(python3 -c "from datetime import datetime, timedelta, timezone; print((datetime.now(timezone.utc) - timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ'))")
    fi

    local commit_line="$commit_msg"
    local commits_fail="${commits_mode}"

    cat > "$MOCKS/gh" << MOCK
#!/usr/bin/env bash
# Dispatch on first two args
subcmd="\$1"
arg2="\$2"
case "\$subcmd-\$arg2" in
    pr-list)
        # The epic's draft PR is open for as long as stages run; it must not stop the sweep.
        [[ "\$*" == *"--head feature/"* ]] && echo '[{"number":1}]' || echo '[]'
        exit 0
        ;;
    api-graphql)
        echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}'
        exit 0
        ;;
    api-*matching-refs*)
        exit 0
        ;;
    issue-comment)
        touch "$MOCKS/gh-comment-posted"
        exit 0
        ;;
    issue-view)
        echo '{"labels":[]}'
        exit 0
        ;;
    api---method)
        # --method DELETE/PATCH/POST: succeed silently
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues\?*)
        echo '[{"number":99,"title":"Test epic"}]'
        exit 0
        ;;
    api-repos/wcjordan/*/issues\?*)
        # Other repos: no stage-in-progress issues
        echo '[]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues/99/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"${labeled_ts}"}]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/commits*)
        if [ "${commits_fail}" = "commits_fail" ]; then
            echo "gh: Bad Gateway (HTTP 502)" >&2
            exit 1
        fi
        # Return commit message for published-stage check (--jq strips JSON; mock returns raw)
        echo "${commit_line}"
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/99/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"${labeled_ts}"}]'
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/99)
        # gh-checklist.sh _fetch_body: return body with one unchecked stage
        echo '{"title":"Test epic","labels":[],"body":"---\n## Implementation Stages\n\n- [ ] Stage 1: Test stage"}'
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/*)
        echo '[]'
        exit 0
        ;;
    api-/repos/*)
        echo '[]'
        exit 0
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

# ---------------------------------------------------------------------------
# GH sweep: stale stage-in-progress issue — releases claim and posts comment
# ---------------------------------------------------------------------------

@test "GH sweep: stale stage-in-progress issue releases claim and posts comment" {
    _gh_mock_body stale ""

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ -f "$MOCKS/gh-comment-posted" ]
    echo "$output" | grep -q "GH sweep: released 1 stale claim(s)"
}

@test "GH sweep: all stages already ticked — comment says final review, not re-queue" {
    _gh_mock_body stale ""
    sed -i.bak -e 's/- \[ \] Stage 1/- [x] Stage 1/' -e "s|touch \"$MOCKS/gh-comment-posted\"|echo \"\$*\" > \"$MOCKS/gh-comment-posted\"|" "$MOCKS/gh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    grep -q "move it to final review" "$MOCKS/gh-comment-posted"
    ! grep -q "re-queue" "$MOCKS/gh-comment-posted"
}

# ---------------------------------------------------------------------------
# GH sweep: stage already published — ticks checklist and releases claim
# ---------------------------------------------------------------------------

@test "GH sweep: stage already on feature branch — ticks checklist instead of commenting" {
    _gh_mock_body stale "Epic-Stage: minordomo-test_epic-99/1"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "Ticked 1 already-published GH stage(s) and released claim"
    # Comment is NOT posted for the already-published case
    [ ! -f "$MOCKS/gh-comment-posted" ]
}

# ---------------------------------------------------------------------------
# GH sweep: non-stale issue (1 hour old) — not swept
# ---------------------------------------------------------------------------

@test "GH sweep: non-stale stage-in-progress issue is not reset" {
    _gh_mock_body fresh ""

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    [ ! -f "$MOCKS/gh-comment-posted" ]
    echo "$output" | grep -q "GH sweep: released 0 stale claim(s)"
}

# ---------------------------------------------------------------------------
# GH sweep: unreadable commits — claim kept, no comment posted
# ---------------------------------------------------------------------------

@test "GH sweep: unreadable commit list keeps claim and logs error" {
    _gh_mock_body stale "" commits_fail

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    # Claim not released: no comment, no "released" in output
    [ ! -f "$MOCKS/gh-comment-posted" ]
    echo "$output" | grep -q "GH sweep: released 0 stale claim(s)"
    echo "$output" | grep -qi "ERROR.*Could not read"
}

# ---------------------------------------------------------------------------
# GH sweep: comment fails — claim is still released
# ---------------------------------------------------------------------------

@test "GH sweep: failed comment still releases claim" {
    _gh_mock_body stale ""

    # Override gh to fail on issue-comment
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
subcmd="$1"
arg2="$2"
case "$subcmd-$arg2" in
    issue-comment)
        exit 1
        ;;
    api-repos/wcjordan/minordomo/issues\?*)
        echo '[{"number":99,"title":"Test epic"}]'
        exit 0
        ;;
    api-repos/wcjordan/*/issues\?*)
        echo '[]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues/99/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/commits*)
        echo ""
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/99)
        echo '{"title":"Test epic","labels":[],"body":"---\n## Implementation Stages\n\n- [ ] Stage 1: Test stage"}'
        exit 0
        ;;
    api-graphql)
        echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}'
        exit 0
        ;;
    api---method)
        touch "$MOCKS/claim-released"
        exit 0
        ;;
    api-/repos/*)
        echo '[]'
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK
    chmod +x "$MOCKS/gh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "GH sweep: released 1 stale claim(s) (1 comment errors)"
}

# ---------------------------------------------------------------------------
# GH sweep: two stale issues in one run — both swept
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# GH sweep: cloud claim — sweep leaves it alone
# ---------------------------------------------------------------------------

@test "GH sweep: stale cloud session claim is left alone" {
    # record created_at (2020-01-01T01:00:00Z) is after the claim time (2020-01-01T00:00:00Z)
    # worker_session.py calls `gh api --paginate <url>`, so match on full args string
    cat > "$MOCKS/gh" << 'MOCK_CLOUD'
#!/usr/bin/env bash
args_str="$*"
# worker_session.py uses: gh api --paginate /repos/.../comments and .../timeline
if [[ "$args_str" == *"issues/99/comments"* ]]; then
    python3 -c "
import json
record = {'epic_key': 'minordomo-test_epic-99', 'branch': 'claude/x-20200101010000',
          'start_stage': 1, 'session_url': '', 'status': 'started'}
body = '<!-- minordomo-worker-session: ' + json.dumps(record) + ' -->'
comments = [{'id': 1, 'body': body, 'user': {'login': 'jenkins-flipperkid[bot]'},
             'created_at': '2020-01-01T01:00:00Z'}]
print(json.dumps(comments))
"
    exit 0
fi
if [[ "$args_str" == *"issues/99/timeline"* ]]; then
    echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
    exit 0
fi
subcmd="$1"
arg2="$2"
case "$subcmd-$arg2" in
    api-repos/wcjordan/minordomo/issues\?*)
        echo '[{"number":99,"title":"Test epic"}]'
        exit 0
        ;;
    api-repos/wcjordan/*/issues\?*)
        echo '[]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues/99/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/99)
        echo '{"title":"Test epic","labels":[],"body":"---\n## Implementation Stages\n\n- [ ] Stage 1: Test stage"}'
        exit 0
        ;;
    api-graphql)
        echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}'
        exit 0
        ;;
    api---method)
        exit 0
        ;;
    api-/repos/*)
        echo '[]'
        exit 0
        ;;
    issue-comment)
        touch "$MOCKS/gh-comment-posted"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK_CLOUD
    chmod +x "$MOCKS/gh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    # Cloud claim: no comment posted, sweep count stays 0
    [ ! -f "$MOCKS/gh-comment-posted" ]
    echo "$output" | grep -q "GH sweep: released 0 stale claim(s)"
}

# ---------------------------------------------------------------------------
# GH sweep: owns-claim returns exit 2 — claim kept, error logged
# ---------------------------------------------------------------------------

@test "GH sweep: owns-claim read error keeps claim and logs error" {
    # worker_session.py uses: gh api --paginate /repos/.../comments and .../timeline
    cat > "$MOCKS/gh" << 'MOCK3'
#!/usr/bin/env bash
args_str="$*"
if [[ "$args_str" == *"issues/99/comments"* ]]; then
    echo "gh: Bad Gateway (HTTP 502)" >&2
    exit 1
fi
if [[ "$args_str" == *"issues/99/timeline"* ]]; then
    echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
    exit 0
fi
subcmd="$1"
arg2="$2"
case "$subcmd-$arg2" in
    api-repos/wcjordan/minordomo/issues\?*)
        echo '[{"number":99,"title":"Test epic"}]'
        exit 0
        ;;
    api-repos/wcjordan/*/issues\?*)
        echo '[]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues/99/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
        exit 0
        ;;
    api-graphql)
        echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}'
        exit 0
        ;;
    issue-comment)
        touch "$MOCKS/gh-comment-posted"
        exit 0
        ;;
    api---method)
        exit 0
        ;;
    api-/repos/*)
        echo '[]'
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK3
    chmod +x "$MOCKS/gh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    # Claim not released: no comment, sweep count stays 0
    [ ! -f "$MOCKS/gh-comment-posted" ]
    echo "$output" | grep -q "GH sweep: released 0 stale claim(s)"
    echo "$output" | grep -qi "ERROR.*Could not determine claim owner"
}

@test "GH sweep: two stale issues are both swept" {
    # Return two stale issues
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
subcmd="$1"
arg2="$2"
case "$subcmd-$arg2" in
    issue-comment)
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues\?*)
        echo '[{"number":99,"title":"Test epic"},{"number":100,"title":"Another epic"}]'
        exit 0
        ;;
    api-repos/wcjordan/*/issues\?*)
        echo '[]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/issues/*/timeline*)
        echo '[{"event":"labeled","label":{"name":"stage-in-progress"},"created_at":"2020-01-01T00:00:00Z"}]'
        exit 0
        ;;
    api-repos/wcjordan/minordomo/commits*)
        echo ""
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/99)
        echo '{"title":"Test epic","labels":[],"body":"---\n## Implementation Stages\n\n- [ ] Stage 1: Test stage"}'
        exit 0
        ;;
    api-/repos/wcjordan/minordomo/issues/100)
        echo '{"title":"Another epic","labels":[],"body":"---\n## Implementation Stages\n\n- [ ] Stage 1: Another stage"}'
        exit 0
        ;;
    api-graphql)
        echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}'
        exit 0
        ;;
    api---method)
        exit 0
        ;;
    api-/repos/*)
        echo '[]'
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK
    chmod +x "$MOCKS/gh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "GH sweep: released 2 stale claim(s)"
}
