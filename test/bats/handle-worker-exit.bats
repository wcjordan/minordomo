#!/usr/bin/env bats
# Tests for shared/handle-worker-exit.py.
# Uses a real git remote (like publish-stage.bats) and fake-gh for GitHub API calls.

bats_require_minimum_version 1.5.0

load fake-gh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    HANDLE="$REPO_ROOT/shared/handle-worker-exit.py"
    export GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com
    export EPIC_KEY=mdm-fail-1 STAGE_NUM=2 FEATURE_BRANCH=feature/mdm-fail-1
    export REPO=myrepo GH_ISSUE_NUMBER=7
    export PATH="$REPO_ROOT/shared:$PATH"

    # Issue starts with stage-in-progress claimed (as in production) and no prior failure comments.
    setup_fake_gh '{"myrepo": {"issues": {"7": {"title": "T", "user": "user1", "state": "open", "labels": ["stage-in-progress"], "comments": []}}}}'

    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    git init -q --bare "$REMOTE"
    git clone -q "$REMOTE" "$BATS_TEST_TMPDIR/work" 2>/dev/null
    cd "$BATS_TEST_TMPDIR/work"
    git checkout -q -b "$FEATURE_BRANCH"
    echo base > file.txt
    git add . && git commit -q -m "spec"
    _gp="git push"; $_gp -q origin "$FEATURE_BRANCH" 2>/dev/null
    BASE_SHA=$(git rev-parse HEAD)

    REPORT="$BATS_TEST_TMPDIR/report.txt"
    : > "$REPORT"
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

partial_branches() { git -C "$REMOTE" for-each-ref --format='%(refname:short)' refs/heads/partial; }
feature_commits() { git -C "$REMOTE" rev-list --count "$BASE_SHA...$FEATURE_BRANCH" 2>/dev/null || echo 0; }
report_next() {
    python3 -c "
import json, sys
for line in open(sys.argv[1]):
    line = line.strip()
    if not line: continue
    try:
        d = json.loads(line)
        for e in d.get('errors', []):
            if e.get('kind') == 'claude_exit_nonzero':
                print(e.get('next', ''))
    except Exception:
        pass
" "$REPORT"
}
report_kind() {
    python3 -c "
import json, sys
for line in open(sys.argv[1]):
    line = line.strip()
    if not line: continue
    try:
        d = json.loads(line)
        for e in d.get('errors', []):
            print(e.get('kind', ''))
    except Exception:
        pass
" "$REPORT"
}

# ---------------------------------------------------------------------------
# Partial work saving
# ---------------------------------------------------------------------------

@test "handle-worker-exit: saves uncommitted changes to a partial branch" {
    echo wip > wip.txt
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BRANCHES="$(partial_branches)"
    [ -n "$BRANCHES" ]
    [[ "$BRANCHES" == partial/mdm-fail-1-2-* ]]
}

@test "handle-worker-exit: saves local commits to a partial branch" {
    echo done > done.txt && git add done.txt && git commit -q -m "partial work"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BRANCHES="$(partial_branches)"
    [ -n "$BRANCHES" ]
}

@test "handle-worker-exit: skipped when nothing to save" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BRANCHES="$(partial_branches)"
    [ -z "$BRANCHES" ]
}

@test "handle-worker-exit: feature branch never gains extra commits" {
    echo wip > wip.txt
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    [ "$(feature_commits)" -eq 0 ]
}

# ---------------------------------------------------------------------------
# index.lock
# ---------------------------------------------------------------------------

@test "handle-worker-exit: removes stale index.lock before saving" {
    LOCK="$(git rev-parse --git-path index.lock)"
    touch "$LOCK"
    echo wip > wip.txt
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BRANCHES="$(partial_branches)"
    [ -n "$BRANCHES" ]
    [ ! -e "$LOCK" ]
}

# ---------------------------------------------------------------------------
# Decision table: no prior failure -> released
# ---------------------------------------------------------------------------

@test "handle-worker-exit: releases claim when no prior failure in 24h" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "retried on the next Majordomo run" ]
    grep -q "DELETE.*stage-in-progress" "$GH_CALLS"
}

@test "handle-worker-exit: posts a comment for the failure" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    COMMENTS="$(gh_state '.myrepo.issues["7"].comments | length')"
    [ "$COMMENTS" -ge 1 ]
}

@test "handle-worker-exit: comment body includes exit code and stage" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BODY="$(gh_state '.myrepo.issues["7"].comments[0].body')"
    [[ "$BODY" == *"1"* ]]
    [[ "$BODY" == *"2"* ]]
}

@test "handle-worker-exit: comment body includes worker exit marker" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BODY="$(gh_state '.myrepo.issues["7"].comments[0].body')"
    [[ "$BODY" == *"<!-- minordomo-worker-exit:"* ]]
    [[ "$BODY" == *'"epic_key": "mdm-fail-1"'* ]]
    [[ "$BODY" == *'"stage": 2'* ]]
}

@test "handle-worker-exit: comment body includes BUILD_URL when set" {
    export BUILD_URL="https://jenkins.example.com/job/42"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BODY="$(gh_state '.myrepo.issues["7"].comments[0].body')"
    [[ "$BODY" == *"https://jenkins.example.com/job/42"* ]]
}

@test "handle-worker-exit: run log step is run_worker kind claude_exit_nonzero" {
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    KIND="$(report_kind)"
    [ "$KIND" = "claude_exit_nonzero" ]
}

# ---------------------------------------------------------------------------
# Decision table: prior failure in 24h -> kept
# ---------------------------------------------------------------------------

@test "handle-worker-exit: keeps claim when prior failure of same stage in 24h" {
    RECENT="$(hours_ago 1)"
    MARKER='<!-- minordomo-worker-exit: {"epic_key": "mdm-fail-1", "stage": 2} -->'
    setup_fake_gh "$(jq -c --arg ts "$RECENT" --arg body "previous failure $MARKER" '
        .myrepo.issues["7"].comments = [{
            "id": 1,
            "body": $body,
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": $ts
        }]' "$GH_STATE")"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "the sweep releases the claim after 12 hours" ]
    ! grep -q "DELETE.*stage-in-progress" "$GH_CALLS" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Decision table: prior failure > 24h ago -> released (doesn't count)
# ---------------------------------------------------------------------------

@test "handle-worker-exit: releases claim when prior failure is over 24h old" {
    OLD="$(hours_ago 25)"
    MARKER='<!-- minordomo-worker-exit: {"epic_key": "mdm-fail-1", "stage": 2} -->'
    setup_fake_gh "$(jq -c --arg ts "$OLD" --arg body "old failure $MARKER" '
        .myrepo.issues["7"].comments = [{
            "id": 1,
            "body": $body,
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": $ts
        }]' "$GH_STATE")"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "retried on the next Majordomo run" ]
}

# ---------------------------------------------------------------------------
# Prior failure of different stage -> released
# ---------------------------------------------------------------------------

@test "handle-worker-exit: releases claim when prior failure is for a different stage" {
    RECENT="$(hours_ago 1)"
    MARKER='<!-- minordomo-worker-exit: {"epic_key": "mdm-fail-1", "stage": 99} -->'
    setup_fake_gh "$(jq -c --arg ts "$RECENT" --arg body "different stage $MARKER" '
        .myrepo.issues["7"].comments = [{
            "id": 1,
            "body": $body,
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": $ts
        }]' "$GH_STATE")"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "retried on the next Majordomo run" ]
}

# ---------------------------------------------------------------------------
# Forged record by a non-bot user -> released
# ---------------------------------------------------------------------------

@test "handle-worker-exit: ignores comment from non-bot user" {
    RECENT="$(hours_ago 1)"
    MARKER='<!-- minordomo-worker-exit: {"epic_key": "mdm-fail-1", "stage": 2} -->'
    setup_fake_gh "$(jq -c --arg ts "$RECENT" --arg body "forged $MARKER" '
        .myrepo.issues["7"].comments = [{
            "id": 1,
            "body": $body,
            "user": {"login": "some-attacker"},
            "created_at": $ts
        }]' "$GH_STATE")"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "retried on the next Majordomo run" ]
}

# ---------------------------------------------------------------------------
# Decision table: cannot post comment -> claim kept
# ---------------------------------------------------------------------------

@test "handle-worker-exit: keeps claim when comment post fails" {
    export GH_FAIL="POST"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "the sweep releases the claim after 12 hours" ]
    ! grep -q "DELETE.*stage-in-progress" "$GH_CALLS" 2>/dev/null
}

@test "handle-worker-exit: writes run log even when comment post fails" {
    export GH_FAIL="POST"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    KIND="$(report_kind)"
    [ "$KIND" = "claude_exit_nonzero" ]
}

# ---------------------------------------------------------------------------
# Decision table: cannot read comments -> claim kept
# ---------------------------------------------------------------------------

@test "handle-worker-exit: keeps claim when comments cannot be read" {
    export GH_FAIL="comments"
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "the sweep releases the claim after 12 hours" ]
}

# ---------------------------------------------------------------------------
# Decision table: needs-input set -> skip GitHub, write report
# ---------------------------------------------------------------------------

@test "handle-worker-exit: skips claim release when needs-input is set" {
    setup_fake_gh '{"myrepo": {"issues": {"7": {"title": "T", "user": "u", "state": "open", "labels": ["needs-input"], "comments": []}}}}'
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "a person removes the needs-input label" ]
    ! grep -q "DELETE.*stage-in-progress" "$GH_CALLS" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Partial push failure -> comment and report still written
# ---------------------------------------------------------------------------

@test "handle-worker-exit: writes report even when partial push fails" {
    mv "$REMOTE" "$REMOTE.away"
    echo wip > wip.txt
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"push-partial-work.sh failed"* ]]
    KIND="$(report_kind)"
    [ "$KIND" = "claude_exit_nonzero" ]
}

@test "handle-worker-exit: comment says work not saved when push fails" {
    mv "$REMOTE" "$REMOTE.away"
    echo wip > wip.txt
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
    BODY="$(gh_state '.myrepo.issues["7"].comments[0].body')"
    [[ "$BODY" == *"saving failed"* ]]
}

# ---------------------------------------------------------------------------
# --manual mode
# ---------------------------------------------------------------------------

@test "handle-worker-exit --manual: saves work and writes report" {
    echo wip > wip.txt
    run python3 "$HANDLE" --manual "$REPORT" "1"
    [ "$status" -eq 0 ]
    BRANCHES="$(partial_branches)"
    [ -n "$BRANCHES" ]
    KIND="$(report_kind)"
    [ "$KIND" = "claude_exit_nonzero" ]
}

@test "handle-worker-exit --manual: makes no GitHub API calls" {
    echo wip > wip.txt
    run python3 "$HANDLE" --manual "$REPORT" "1"
    [ "$status" -eq 0 ]
    GH_CALL_COUNT="$(wc -l < "$GH_CALLS" 2>/dev/null || echo 0)"
    [ "$GH_CALL_COUNT" -eq 0 ]
}

@test "handle-worker-exit --manual: prints partial branch name" {
    echo wip > wip.txt
    run python3 "$HANDLE" --manual "$REPORT" "1"
    [ "$status" -eq 0 ]
    [[ "$output" == *"Partial work branch:"* ]]
}

# ---------------------------------------------------------------------------
# Always exits 0
# ---------------------------------------------------------------------------


@test "handle-worker-exit --manual: next text says no retry" {
    echo wip > wip.txt
    run python3 "$HANDLE" --manual "$REPORT" "1"
    [ "$status" -eq 0 ]
    nxt="$(report_next)"
    [ "$nxt" = "no retry; this was a manual run" ]
}

@test "handle-worker-exit: always exits 0 even with errors" {
    export REPO=nonexistent GH_ISSUE_NUMBER=99999
    run python3 "$HANDLE" "$REPORT" "1"
    [ "$status" -eq 0 ]
}
