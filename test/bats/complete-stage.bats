#!/usr/bin/env bats
# Tests for shared/complete-stage.sh

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    COMPLETE="$REPO_ROOT/shared/complete-stage.sh"
    export CALLS="$BATS_TEST_TMPDIR/calls.log"
    export GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com
    export EPIC_KEY=mdm-1 STAGE_NUM=1
    export REPO=myrepo GH_ISSUE_NUMBER=7 BASE_BRANCH=main
    : > "$CALLS"

    # Default checklist: two stages, both unchecked.
    export CHECKLIST_BODY
    CHECKLIST_BODY="$(printf '## Implementation Stages\n\n- [ ] Stage 1: Add widgets\n- [ ] Stage 2: More work\n')"

    local mocks="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$mocks"

    # gh mock: returns the ticked body after a PATCH (so first-unchecked reflects the tick).
    cat > "$mocks/gh" <<'MOCK'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS"
if [ "${GH_DOWN:-}" = 1 ] || { [ "${GH_DOWN:-}" = after-tick ] && [ -e "$CALLS.ticked" ]; }; then
    echo "gh: Bad credentials (HTTP 401)" >&2; exit 1
fi
[[ "$*" != *"--method PATCH"* ]] || touch "$CALLS.ticked"
case "$1 $2" in
    "pr list") echo "${PR_LIST:-[]}" ;;
    "issue view") echo '{"title":"Add widgets"}' ;;
    "pr create") [ -z "${GH_FAIL:-}" ] || exit 1; echo "https://github.com/wcjordan/myrepo/pull/9" ;;
    "api graphql") echo '{"data":{"repository":{"issue":{"lastEditedAt":null,"editor":null}}}}' ;;
    "api /repos/wcjordan/"*"/issues/"*)
        if [[ "$*" == *"--method"* ]]; then
            :
        else
            # After a tick PATCH, return the body with stage 1 ticked so first-unchecked is accurate.
            python3 -c "
import json, os
body = os.environ.get('CHECKLIST_BODY', '')
ticked_file = os.environ.get('CALLS', '') + '.ticked'
if os.path.exists(ticked_file):
    body = body.replace('- [ ] Stage 1:', '- [x] Stage 1:')
print(json.dumps({'body': body}))
"
        fi
        ;;
    "api /repos/wcjordan/"*"/labels"*) echo '[]' ;;
    "api --method") : ;;
    *) : ;;
esac
MOCK
    chmod +x "$mocks/gh"
    export PATH="$mocks:$PATH"
}

@test "middle stage: opens PR, ticks checklist, outputs pr_url and all_done=false" {
    run --separate-stderr "$COMPLETE" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER" 1
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
result = json.load(sys.stdin)
assert 'pr_url' in result, repr(result)
assert result['all_done'] is False, repr(result)
"
    grep -q "pr create --draft" "$CALLS"
    grep -q "PATCH.*issues" "$CALLS" || grep -q "api --method PATCH" "$CALLS"
}

@test "last stage: all_done=true and transitions to awaiting-final-review" {
    export CHECKLIST_BODY
    CHECKLIST_BODY="$(printf '## Implementation Stages\n\n- [ ] Stage 1: Add widgets\n')"
    run --separate-stderr "$COMPLETE" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER" 1
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
result = json.load(sys.stdin)
assert result['all_done'] is True, repr(result)
"
    grep -q "state:awaiting-final-review\|awaiting-final-review" "$CALLS"
}

@test "failed tick: exits 1 and outputs valid JSON" {
    export GH_DOWN=1
    run --separate-stderr "$COMPLETE" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER" 1
    [ "$status" -eq 1 ]
    echo "$output" | python3 -c "
import json, sys
result = json.load(sys.stdin)
assert 'pr_url' in result, repr(result)
assert 'all_done' in result, repr(result)
"
}

@test "failed PR open: warns but still ticks and exits 0" {
    export GH_FAIL=1
    run --separate-stderr "$COMPLETE" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER" 1
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
result = json.load(sys.stdin)
assert result['pr_url'] == '', repr(result)
assert result['all_done'] is False, repr(result)
"
    grep -q "PATCH.*issues" "$CALLS" || grep -q "api --method PATCH" "$CALLS"
}

@test "checklist unreadable after tick: all_done=null, exits 0" {
    export GH_DOWN=after-tick
    run --separate-stderr "$COMPLETE" "$REPO" "$BASE_BRANCH" "$EPIC_KEY" "$GH_ISSUE_NUMBER" 1
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
result = json.load(sys.stdin)
assert result['all_done'] is None, repr(result)
"
    ! grep -q "awaiting-final-review" "$CALLS"
}
