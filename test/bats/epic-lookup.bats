#!/usr/bin/env bats
# Tests for shared/resolve-epic-key.sh, shared/plan-pr-state.sh and shared/gh-list-epics.sh

load fake-gh

setup() {
    setup_fake_gh '{"chalk":{
      "refs":["heads/feature/chalk-old_title-5","heads/feature/chalk-other-15","heads/feature/chalk-ab1"],
      "pulls":[{"base":"feature/chalk-ab1","head":"task/chalk-ab1.1","state":"closed","merged":true},
               {"base":"feature/open-1","head":"task/open-1","state":"open"},
               {"base":"feature/closed-1","head":"task/closed-1","state":"closed"},
               {"base":"feature/closed-1","head":"fix/typo","state":"closed","merged":true}],
      "issues":{
        "5":{"title":"New title!","labels":["state:planning","P1"]},
        "6":{"title":"Dark mode","labels":["state:planning","needs-input"]},
        "7":{"title":"Migrated","labels":["state:planning","epic-key:chalk-ab1","P0"]},
        "8":{"title":"By app","labels":["state:planning"],"user":"jenkins-flipperkid[bot]"},
        "9":{"title":"Stranger","labels":["state:planning"],"user":"stranger"},
        "10":{"title":"PR","labels":["state:planning"],"is_pr":true},
        "11":{"title":"Paused","labels":["state:planning","state:blocked-untrusted-edit"]},
        "12":{"title":"Closed","labels":["state:planning"],"state":"closed"}}}}'
}
key() { run "$REPO_ROOT/shared/resolve-epic-key.sh" chalk "$1"; }
plan() { run "$REPO_ROOT/shared/plan-pr-state.sh" chalk "$1"; }

@test "epic key: derived from the title for a new issue" { key 6; [ "$output" = chalk-dark_mode-6 ]; }
@test "epic key: an existing feature branch wins after a rename" { key 5; [ "$output" = chalk-old_title-5 ]; }
@test "epic key: the epic-key label wins" { key 7; [ "$output" = chalk-ab1 ]; }
@test "epic key: fails rather than guess when GitHub can't be read" {
    GH_FAIL=matching-refs key 5
    [ "$status" -ne 0 ]; [[ "$output" != *new_title* ]]
}

@test "plan PR: merged, from a task/ branch" { plan chalk-ab1; [ "$output" = merged ]; }
@test "plan PR: open" { plan open-1; [ "$output" = open ]; }
@test "plan PR: closed unmerged, or merged from a non-task branch, is none" { plan closed-1; [ "$output" = none ]; }
@test "plan PR: GitHub failure is an error, not none" { GH_FAIL=pulls plan open-1; [ "$status" -ne 0 ]; }

@test "list epics: filters by author, PRs, blocked and closed; sorted by priority" {
    run "$REPO_ROOT/shared/gh-list-epics.sh" chalk state:planning
    [ "$status" -eq 0 ]
    [ "$(jq -c '[.[] | [.number, .epic_key, .priority, .needs_input]]' <<< "$output")" = \
      '[[7,"chalk-ab1",0,false],[5,"chalk-old_title-5",1,false],[6,"chalk-dark_mode-6",2,true],[8,"chalk-by_app-8",2,false]]' ]
}
@test "list epics: prints an empty array when there are none" {
    run "$REPO_ROOT/shared/gh-list-epics.sh" chalk state:implementing
    [ "$status" -eq 0 ]; [ "$output" = "[]" ]
}
@test "list epics: fails when GitHub can't be read" {
    GH_FAIL="issues?labels" run "$REPO_ROOT/shared/gh-list-epics.sh" chalk state:planning
    [ "$status" -ne 0 ]
}
@test "list epics: the state argument selects open, closed or all, with the same filters" {
    list() { "$REPO_ROOT/shared/gh-list-epics.sh" chalk state:planning "$@" | jq -c '[.[] | [.number, .state]]'; }
    [ "$(list closed)" = '[[12,"closed"]]' ]
    [ "$(list all)" = '[[7,"open"],[5,"open"],[6,"open"],[8,"open"],[12,"closed"]]' ]
    [ "$(list open)" = '[[7,"open"],[5,"open"],[6,"open"],[8,"open"]]' ]
    [ "$(list)" = "$(list open)" ]
}
@test "list epics: an unknown state is rejected with exit 2" {
    run "$REPO_ROOT/shared/gh-list-epics.sh" chalk state:planning merged
    [ "$status" -eq 2 ]; [[ "$output" == Usage:* ]]
    [ ! -s "$GH_CALLS" ]
}
