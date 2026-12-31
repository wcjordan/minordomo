#!/usr/bin/env bats
# Tests for shared/requeue-planning.sh

load fake-gh

REVIEW="state:plan-awaiting-review"

# awaiting <session started N hours ago> [extra labels JSON] [extra timeline JSON] [pulls JSON]
awaiting() {
    setup_fake_gh "$(jq -n --arg r "$REVIEW" --arg t "$(hours_ago "$1")" --argjson l "${2:-[]}" \
        --argjson tl "${3:-[]}" --argjson p "${4:-[]}" \
        '{chalk:{pulls:$p,issues:{"5":{title:"T",labels:([$r]+$l),
          timeline:([{event:"labeled",created_at:$t,label:{name:$r}}]+$tl)}}}}')"
}
labeled() { echo "[{\"event\":\"labeled\",\"created_at\":\"$(hours_ago "$2")\",\"label\":{\"name\":\"$1\"}}]"; }
requeue() { run "$REPO_ROOT/shared/requeue-planning.sh"; echo "$output"; }
labels() { gh_state '.chalk.issues["5"].labels | join(",")'; }
comments() { gh_state '.chalk.issues["5"].comments // [] | length'; }

@test "session still running: left alone" { awaiting 1; requeue; [ "$status" -eq 0 ]; [ "$(labels)" = "$REVIEW" ]; }
@test "session asked questions: requeued at once, needs-input kept" {
    awaiting 1 '["needs-input"]' "$(labeled needs-input 0.5)"; requeue
    [ "$(labels)" = "needs-input,state:planning" ]; [ "$(comments)" -eq 0 ]
}
@test "questions already answered and label removed: requeued" {
    awaiting 1 '[]' "$(labeled needs-input 0.5)"; requeue
    [ "$(labels)" = "state:planning" ]
}
@test "questions from an earlier session don't requeue a running one" {
    awaiting 1 '[]' "$(labeled needs-input 9)"; requeue
    [ "$(labels)" = "$REVIEW" ]
}
@test "session crashed: requeued after 12 hours with a comment" {
    awaiting 13; requeue
    [ "$(labels)" = "state:planning" ]; [ "$(comments)" -eq 1 ]
}
@test "plan PR open or merged: left alone however old" {
    for pr in '"state":"open"' '"state":"closed","merged":true'; do
        awaiting 99 '["needs-input"]' '[]' "[{\"base\":\"feature/chalk-t-5\",\"head\":\"task/chalk-t-5\",$pr}]"; requeue
        [ "$status" -eq 0 ]; [ "$(labels)" = "$REVIEW,needs-input" ]
    done
}
@test "plan PR can't be read: left alone, exits non-zero" {
    awaiting 13; GH_FAIL=pulls requeue
    [ "$status" -ne 0 ]; [ "$(labels)" = "$REVIEW" ]
}

@test "dry-run: prints Would requeue, makes no writes" {
    awaiting 13
    MAJORDOMO_DRY_RUN=1 requeue
    [ "$status" -eq 0 ]
    [[ "$output" == *"Would requeue chalk#5 for planning (stale)"* ]]
    ! grep -qE '\-\-method (POST|PATCH|DELETE)' "$GH_CALLS"
}
