#!/usr/bin/env bats
# Tests for shared/gh-verify-trusted-edit.sh

load fake-gh

BLOCKED="state:blocked-untrusted-edit"

# issue_state <editor or empty> <edited_at or empty> [timeline JSON] [labels JSON]
issue_state() {
    setup_fake_gh "$(jq -n --arg e "$1" --arg t "$2" --argjson tl "${3:-[]}" --argjson l "${4:-[]}" \
        '{chalk:{issues:{"42":{title:"T",labels:$l,timeline:$tl,
          editor:(if $e=="" then null else $e end),edited_at:(if $t=="" then null else $t end)}}}}')"
}
verify() { run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" chalk 42; }
unlabeled() { echo "[{\"event\":\"unlabeled\",\"created_at\":\"$1\",\"label\":{\"name\":\"$BLOCKED\"},\"actor\":{\"login\":\"$2\"}}]"; }

@test "never edited: ok" { issue_state "" ""; verify; [ "$status" -eq 0 ]; }
@test "edited by an allowed user: ok" { issue_state wcjordan 2026-01-02T00:00:00Z; verify; [ "$status" -eq 0 ]; }
@test "edited by the pipeline's app account: ok" { issue_state "jenkins-flipperkid[bot]" 2026-01-02T00:00:00Z; verify; [ "$status" -eq 0 ]; }

@test "edited by someone else: blocks, labels and comments" {
    issue_state intruder 2026-01-02T00:00:00Z; verify
    [ "$status" -eq 1 ]
    [ "$(gh_state '.chalk.issues["42"].labels[0]')" = "$BLOCKED" ]
    [[ "$(gh_state '.chalk.issues["42"].comments[0]')" == *intruder* ]]
}
@test "deleted editor account: blocks" { issue_state "" 2026-01-02T00:00:00Z; verify; [ "$status" -eq 1 ]; }
@test "already blocked: does not comment again" {
    issue_state intruder 2026-01-02T00:00:00Z '[]' "[\"$BLOCKED\"]"; verify
    [ "$status" -eq 1 ]
    [ "$(gh_state '.chalk.issues["42"].comments')" = null ]
}

@test "allowed user removed the label after the edit: ok" {
    issue_state intruder 2026-01-02T00:00:00Z "$(unlabeled 2026-01-03T00:00:00Z wcjordan)"; verify
    [ "$status" -eq 0 ]
}
@test "label was removed before a newer edit: blocks" {
    issue_state intruder 2026-01-04T00:00:00Z "$(unlabeled 2026-01-03T00:00:00Z wcjordan)"; verify
    [ "$status" -eq 1 ]
}
@test "label removed by someone not allowed: blocks" {
    issue_state intruder 2026-01-02T00:00:00Z "$(unlabeled 2026-01-03T00:00:00Z intruder)"; verify
    [ "$status" -eq 1 ]
}

@test "GitHub unreachable: exits 2 without blocking the issue" {
    issue_state intruder 2026-01-02T00:00:00Z
    GH_FAIL=graphql verify
    [ "$status" -eq 2 ]
    [ "$(gh_state '.chalk.issues["42"].labels | length')" -eq 0 ]
}
@test "missing arguments: exits non-zero" {
    issue_state "" ""
    run "$REPO_ROOT/shared/gh-verify-trusted-edit.sh" chalk
    [ "$status" -ne 0 ]
}

@test "untrusted edit in dry-run: exits 1 but does not label or comment" {
    issue_state intruder 2026-01-02T00:00:00Z
    MAJORDOMO_DRY_RUN=1 verify
    [ "$status" -eq 1 ]
    [ "$(gh_state '.chalk.issues["42"].labels | length')" -eq 0 ]
    [ "$(gh_state '.chalk.issues["42"].comments')" = null ]
    ! grep -qE '\-\-method (POST|PATCH|DELETE)' "$GH_CALLS"
}
