#!/usr/bin/env bats
# Tests for shared/gh-epic-key.sh

REPO_ROOT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
}

@test "basic: lowercases and slugifies title" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" minordomo 99 "Add Feature with Multiple Words"
    [ "$status" -eq 0 ]
    [ "$output" = "minordomo-add_feature_with_multiple_words-99" ]
}

@test "simple title matches design-decisions example" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" minordomo 99 "add feature"
    [ "$status" -eq 0 ]
    [ "$output" = "minordomo-add_feature-99" ]
}

@test "handles special characters and punctuation" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" chalk 99 "Add OAuth2.0 (PKCE) support!"
    [ "$status" -eq 0 ]
    [ "$output" = "chalk-add_oauth2_0_pkce_support-99" ]
}

@test "strips leading and trailing underscores from slug" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" myrepo 1 "  leading and trailing spaces  "
    [ "$status" -eq 0 ]
    [ "$output" = "myrepo-leading_and_trailing_spaces-1" ]
}

@test "collapses multiple non-alphanumeric chars into one underscore" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" myrepo 5 "foo --- bar"
    [ "$status" -eq 0 ]
    [ "$output" = "myrepo-foo_bar-5" ]
}

@test "missing arguments exits non-zero" {
    run "$REPO_ROOT/shared/gh-epic-key.sh" myrepo 5
    [ "$status" -ne 0 ]
}

@test "missing all arguments exits non-zero" {
    run "$REPO_ROOT/shared/gh-epic-key.sh"
    [ "$status" -ne 0 ]
}
