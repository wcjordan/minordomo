#!/usr/bin/env bats
# Tests for shared/ensure-gh-labels.sh

load fake-gh

setup() { setup_fake_gh '{"chalk":{"labels":["bug"]}}'; }

@test "creates all pipeline labels" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -eq 0 ]
    [ "$(gh_state '.chalk.labels | length')" -eq 11 ]
    [ "$(gh_state '.chalk.labels | index("state:blocked-untrusted-edit") != null')" = true ]
    [ "$(gh_state '.chalk.labels | index("backlog") != null')" = true ]
    [ "$(gh_state '.chalk.labels | index("pipeline-failure") != null')" = true ]
    [ "$(gh_state '.chalk.labels | index("pipeline-heartbeat") != null')" = true ]
}

@test "second run succeeds and creates nothing" {
    "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    : > "$GH_CALLS"
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -eq 0 ]
    run grep POST "$GH_CALLS"
    [ "$status" -ne 0 ]
}

@test "creates only the missing labels" {
    setup_fake_gh '{"chalk":{"labels":["pipeline-ingested","state:planning"]}}'
    run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -eq 0 ]
    [ "$(grep -c POST "$GH_CALLS")" -eq 8 ]
}

@test "exits non-zero if labels can't be listed or created" {
    GH_FAIL="--paginate" run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -ne 0 ]
    GH_FAIL="POST" run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -ne 0 ]
}

@test "missing argument: exits non-zero" {
    run "$REPO_ROOT/shared/ensure-gh-labels.sh"
    [ "$status" -ne 0 ]
}

@test "dry-run: exits 0 without calling any API" {
    MAJORDOMO_DRY_RUN=1 run "$REPO_ROOT/shared/ensure-gh-labels.sh" chalk
    [ "$status" -eq 0 ]
    [ ! -s "$GH_CALLS" ]
}
