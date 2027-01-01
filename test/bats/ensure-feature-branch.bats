#!/usr/bin/env bats
# Tests for shared/ensure-feature-branch.sh

bats_require_minimum_version 1.5.0

load fake-gh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/ensure-feature-branch.sh"

    # State with a base branch ref and no feature branch
    setup_fake_gh '{"chalk":{"refs":["heads/main"],"issues":{},"labels":[],"pulls":[]}}'
}

@test "creates feature branch when it does not exist" {
    run "$SCRIPT" chalk main chalk-my_feature-5
    [ "$status" -eq 0 ]
    # Feature branch should now exist in refs
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" == *"heads/feature/chalk-my_feature-5"* ]]
}

@test "no-op when feature branch already exists" {
    # Pre-populate the feature branch
    setup_fake_gh '{"chalk":{"refs":["heads/main","heads/feature/chalk-existing-10"],"issues":{},"labels":[],"pulls":[]}}'

    run "$SCRIPT" chalk main chalk-existing-10
    [ "$status" -eq 0 ]
    # Still just one feature branch entry
    COUNT=$(gh_state '[.chalk.refs[] | select(startswith("heads/feature/chalk-existing-10"))] | length')
    [[ "$COUNT" == "1" ]]
}

@test "exits 2 when wrong number of arguments" {
    run "$SCRIPT" chalk main
    [ "$status" -eq 2 ]
}

@test "fails when base branch does not exist" {
    setup_fake_gh '{"chalk":{"refs":[],"issues":{},"labels":[],"pulls":[]}}'
    run "$SCRIPT" chalk nonexistent-base chalk-my_feature-5
    [ "$status" -ne 0 ]
    # Feature branch must not be created
    COUNT=$(gh_state '[.chalk.refs[] | select(startswith("heads/feature/"))] | length')
    [[ "$COUNT" == "0" ]]
}

@test "dry run: prints message and creates nothing" {
    MAJORDOMO_DRY_RUN=1 run "$SCRIPT" chalk main chalk-my_feature-5
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry-run"* ]]
    # No branch created
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" != *"feature/chalk-my_feature-5"* ]]
}
