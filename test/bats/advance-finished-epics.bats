#!/usr/bin/env bats
# Tests for shared/advance-finished-epics.sh

load fake-gh

IMPL="state:implementing"
FINAL="state:awaiting-final-review"

# epic <second stage: x or space> [extra labels JSON]. The first stage is always ticked.
epic() {
    setup_fake_gh "$(jq -n --arg s "$IMPL" --argjson l "${2:-[]}" \
        --arg b "$(printf 'Text\n\n---\n## Implementation Stages\n\n- [x] Stage 1: A\n- [%s] Stage 2: B' "$1")" \
        '{chalk:{issues:{"5":{title:"T",body:$b,labels:([$s]+$l)}}}}')"
}
advance() { run "$REPO_ROOT/shared/advance-finished-epics.sh"; echo "$output"; }
labels() { gh_state '.chalk.issues["5"].labels | join(",")'; }

@test "all stages ticked, no claim: moved to final review" {
    epic x; advance
    [ "$status" -eq 0 ]; [ "$(labels)" = "$FINAL" ]
    [[ "$output" == *"Moved chalk#5 to final review"* ]]
}
@test "a stage is left: left alone" { epic ' '; advance; [ "$status" -eq 0 ]; [ "$(labels)" = "$IMPL" ]; }
@test "still claimed: left alone" {
    epic x '["stage-in-progress"]'; advance
    [ "$status" -eq 0 ]; [ "$(labels)" = "$IMPL,stage-in-progress" ]
}
@test "needs input: left alone" {
    epic x '["needs-input"]'; advance
    [ "$status" -eq 0 ]; [ "$(labels)" = "$IMPL,needs-input" ]
}
@test "only the old label was left behind: removed" {
    epic x "[\"$FINAL\"]"; advance
    [ "$status" -eq 0 ]; [ "$(labels)" = "$FINAL" ]
}
@test "claims can't be read: left alone, exits non-zero" {
    epic x; GH_FAIL=labels=stage-in-progress advance
    [ "$status" -ne 0 ]; [ "$(labels)" = "$IMPL" ]
}
@test "no checklist: left alone, exits non-zero" {
    setup_fake_gh "{\"chalk\":{\"issues\":{\"5\":{\"title\":\"T\",\"body\":\"Text\",\"labels\":[\"$IMPL\"]}}}}"; advance
    [ "$status" -ne 0 ]; [ "$(labels)" = "$IMPL" ]
}
@test "one epic can't be checked: the others are still moved" {
    epic x
    jq --arg s "$IMPL" '.minordomo={issues:{"7":{title:"U",body:"Text",labels:[$s]}}}' "$GH_STATE" > "$GH_STATE.new"
    mv "$GH_STATE.new" "$GH_STATE"; advance
    [ "$status" -ne 0 ]; [ "$(labels)" = "$FINAL" ]
}

@test "dry-run: prints Would move, makes no writes, labels unchanged" {
    epic x
    MAJORDOMO_DRY_RUN=1 advance
    [ "$status" -eq 0 ]; [ "$(labels)" = "$IMPL" ]
    [[ "$output" == *"Would move chalk#5 to final review"* ]]
    ! grep -qE '\-\-method (POST|PATCH|DELETE)' "$GH_CALLS"
}
