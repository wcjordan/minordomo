#!/usr/bin/env bats
# Tests for shared/delete-epic-branches.sh

bats_require_minimum_version 1.5.0

load fake-gh

SCRIPT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/delete-epic-branches.sh"

    # State with feature branch, work branch, and partial branch for the epic
    setup_fake_gh '{"chalk":{"refs":[
        "heads/main",
        "heads/feature/chalk-my_epic-5",
        "heads/claude/chalk-my_epic-5-20230101120000",
        "heads/claude/chalk-my_epic-5-20230101120000-partial",
        "heads/feature/chalk-other_epic-9",
        "heads/claude/chalk-other_epic-9-20230102120000"
    ],"issues":{},"labels":[],"pulls":[]}}'
}

@test "deletes feature, work, and partial branches for the epic" {
    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" != *"heads/feature/chalk-my_epic-5"* ]]
    [[ "$REFS" != *"heads/claude/chalk-my_epic-5-20230101120000"* ]]
    [[ "$REFS" != *"heads/claude/chalk-my_epic-5-20230101120000-partial"* ]]
}

@test "does not delete branches for other epics" {
    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" == *"heads/feature/chalk-other_epic-9"* ]]
    [[ "$REFS" == *"heads/claude/chalk-other_epic-9-20230102120000"* ]]
}

@test "succeeds when feature branch is already gone" {
    setup_fake_gh '{"chalk":{"refs":[
        "heads/claude/chalk-my_epic-5-20230101120000"
    ],"issues":{},"labels":[],"pulls":[]}}'
    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    # Work branch also gone
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" != *"chalk-my_epic-5"* ]]
}

@test "succeeds when no branches exist for the epic" {
    setup_fake_gh '{"chalk":{"refs":["heads/main"],"issues":{},"labels":[],"pulls":[]}}'
    run "$SCRIPT" chalk chalk-no_branches-99
    [ "$status" -eq 0 ]
}

@test "exits 2 when wrong number of arguments" {
    run "$SCRIPT" chalk
    [ "$status" -eq 2 ]
}

@test "dry run: prints message and deletes nothing" {
    MAJORDOMO_DRY_RUN=1 run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry-run"* ]]
    # Branches still present
    REFS=$(gh_state '.chalk.refs | join(",")')
    [[ "$REFS" == *"heads/feature/chalk-my_epic-5"* ]]
    [[ "$REFS" == *"heads/claude/chalk-my_epic-5-20230101120000"* ]]
}

@test "does not match another epic whose key starts with the same prefix" {
    # chalk-my_epic-5 must not match chalk-my_epic-50
    setup_fake_gh '{"chalk":{"refs":[
        "heads/feature/chalk-my_epic-5",
        "heads/feature/chalk-my_epic-50",
        "heads/claude/chalk-my_epic-5-20230101120000",
        "heads/claude/chalk-my_epic-50-20230101120000"
    ],"issues":{},"labels":[],"pulls":[]}}'

    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    # Epic -5 branches gone
    COUNT=$(gh_state '[.chalk.refs[] | select(contains("chalk-my_epic-5-") or . == "heads/feature/chalk-my_epic-5")] | length')
    [[ "$COUNT" == "0" ]]
    REFS=$(gh_state '.chalk.refs | join(",")')
    # Epic -50 branches kept
    [[ "$REFS" == *"heads/feature/chalk-my_epic-50"* ]]
    [[ "$REFS" == *"heads/claude/chalk-my_epic-50-20230101120000"* ]]
}

# Make deletions of the given refs fail with a ruleset violation; no arguments clears them.
protect_refs() {
    local state
    state="$(jq '.chalk.protected_refs = $ARGS.positional' "$GH_STATE" --args "$@")"
    echo "$state" > "$GH_STATE"
}

@test "exits 1 and deletes nothing when the claude/ branches can't be listed" {
    before="$(gh_state '.chalk.refs')"
    GH_FAIL=matching-refs run --separate-stderr "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"failed to list claude/chalk-my_epic-5-"* ]]
    [ "$(gh_state '.chalk.refs')" = "$before" ]
    run grep DELETE "$GH_CALLS"
    [ "$status" -eq 1 ]
}

@test "a failed claude/ deletion exits 1, still deletes the others and keeps the feature branch; a retry finishes" {
    protect_refs heads/claude/chalk-my_epic-5-20230101120000
    run --separate-stderr "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"failed to delete heads/claude/chalk-my_epic-5-20230101120000 "*"rule violations"* ]]
    [ "$(gh_state '[.chalk.refs[] | select(contains("my_epic-5"))] | join(",")')" = \
      "heads/feature/chalk-my_epic-5,heads/claude/chalk-my_epic-5-20230101120000" ]

    protect_refs
    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    [ "$(gh_state '[.chalk.refs[] | select(contains("my_epic-5"))] | length')" = 0 ]
}

@test "exits 1 when the feature branch deletion is refused with a 422; a retry finishes" {
    protect_refs heads/feature/chalk-my_epic-5
    run --separate-stderr "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 1 ]
    [[ "$stderr" == *"failed to delete heads/feature/chalk-my_epic-5 "*"HTTP 422"* ]]
    [ "$(gh_state '[.chalk.refs[] | select(contains("my_epic-5"))] | join(",")')" = "heads/feature/chalk-my_epic-5" ]

    protect_refs
    run "$SCRIPT" chalk chalk-my_epic-5
    [ "$status" -eq 0 ]
    [ "$(gh_state '[.chalk.refs[] | select(contains("my_epic-5"))] | length')" = 0 ]
}
