#!/usr/bin/env bats
# Tests for shared/gh-list-impl-ready.sh

bats_require_minimum_version 1.5.0

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/gh-list-impl-ready.sh"

    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"
    export STATE="$BATS_TEST_TMPDIR/state"
    mkdir -p "$STATE"

    # Default: no epics
    echo '[]' > "$STATE/epics"
    echo '' > "$STATE/first_unchecked"
    echo 'not-claimed' > "$STATE/claim_status"

    # Mock gh-list-epics.sh (called with repo and label)
    # Only returns epics for 'minordomo'; other repos return empty.
    cat > "$MOCKS/gh-list-epics.sh" << 'MOCK'
#!/usr/bin/env bash
[ "$1" = "minordomo" ] && cat "$STATE/epics" || echo '[]'
MOCK

    # Mock gh-claim-stage.sh (is-claimed action)
    cat > "$MOCKS/gh-claim-stage.sh" << 'MOCK'
#!/usr/bin/env bash
# $1=action $2=repo $3=issue_number
if [ "$1" = "is-claimed" ]; then
    if [ "$(cat "$STATE/claim_status")" = "claimed" ]; then
        exit 0
    else
        exit 1
    fi
fi
exit 1
MOCK

    # Mock gh-checklist.sh (first-unchecked action)
    cat > "$MOCKS/gh-checklist.sh" << 'MOCK'
#!/usr/bin/env bash
# $1=action $2=repo $3=issue_number
if [ "$1" = "first-unchecked" ]; then
    result="$(cat "$STATE/first_unchecked")"
    [ "${CHECKLIST_FAIL:-}" = "1" ] && exit 1
    echo "$result"
    exit 0
fi
exit 1
MOCK

    chmod +x "$MOCKS/gh-list-epics.sh" "$MOCKS/gh-claim-stage.sh" "$MOCKS/gh-checklist.sh"
}

@test "empty: no epics, returns empty array" {
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "import json,sys; a=json.load(sys.stdin); print(len(a))")
    [ "$result" -eq 0 ]
}

@test "one implementing epic with unchecked stage 1 is returned" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":false}]' > "$STATE/epics"
    echo '1' > "$STATE/first_unchecked"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
items = json.load(sys.stdin)
matches = [e for e in items if e['epic_key'] == 'minordomo-add_feature-10']
assert len(matches) == 1, f'expected 1 match, got {items}'
e = matches[0]
assert e['start_stage_num'] == 1
assert e['has_done_stages'] == False
assert e['priority'] == 2
assert e['repo'] == 'minordomo'
"
}

@test "needs_input epic is excluded" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":true}]' > "$STATE/epics"
    echo '1' > "$STATE/first_unchecked"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "
import json,sys
items=json.load(sys.stdin)
print(len([e for e in items if e.get('epic_key')=='minordomo-add_feature-10']))")
    [ "$result" -eq 0 ]
}

@test "claimed epic is excluded" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":false}]' > "$STATE/epics"
    echo '1' > "$STATE/first_unchecked"
    echo 'claimed' > "$STATE/claim_status"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "
import json,sys
items=json.load(sys.stdin)
print(len([e for e in items if e.get('epic_key')=='minordomo-add_feature-10']))")
    [ "$result" -eq 0 ]
}

@test "epic with all stages done (empty first-unchecked) is excluded" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":false}]' > "$STATE/epics"
    echo '' > "$STATE/first_unchecked"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "
import json,sys
items=json.load(sys.stdin)
print(len([e for e in items if e.get('epic_key')=='minordomo-add_feature-10']))")
    [ "$result" -eq 0 ]
}

@test "checklist read failure logs to stderr and excludes epic" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":false}]' > "$STATE/epics"
    export CHECKLIST_FAIL=1
    run --separate-stderr "$SCRIPT"
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "
import json,sys
items=json.load(sys.stdin)
print(len([e for e in items if e.get('epic_key')=='minordomo-add_feature-10']))")
    [ "$result" -eq 0 ]
    [[ "$stderr" == *"checklist read failed"* ]]
}

@test "has_done_stages is true when start_stage_num > 1" {
    echo '[{"number":10,"title":"Add feature","epic_key":"minordomo-add_feature-10","priority":2,"needs_input":false}]' > "$STATE/epics"
    echo '3' > "$STATE/first_unchecked"
    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
items = json.load(sys.stdin)
matches = [e for e in items if e.get('epic_key') == 'minordomo-add_feature-10']
assert matches[0]['has_done_stages'] == True
assert matches[0]['start_stage_num'] == 3
"
}

@test "sorting: has_done_stages desc, then priority asc, then issue_number asc" {
    echo '[
        {"number":20,"title":"B","epic_key":"minordomo-b-20","priority":2,"needs_input":false},
        {"number":10,"title":"A","epic_key":"minordomo-a-10","priority":2,"needs_input":false}
    ]' > "$STATE/epics"

    # First epic (number 20) has done stages (stage 3), second (number 10) is on stage 1
    cat > "$MOCKS/gh-checklist.sh" << 'MOCK'
#!/usr/bin/env bash
if [ "$1" = "first-unchecked" ]; then
    if [ "$3" = "20" ]; then echo "3"; else echo "1"; fi
    exit 0
fi
exit 1
MOCK
    chmod +x "$MOCKS/gh-checklist.sh"

    run "$SCRIPT"
    [ "$status" -eq 0 ]
    echo "$output" | python3 -c "
import json, sys
items = json.load(sys.stdin)
# Filter to our test epics
test_items = [e for e in items if e['epic_key'] in ('minordomo-b-20', 'minordomo-a-10')]
assert len(test_items) == 2, f'expected 2 test items, got {test_items}'
# has_done_stages=True (issue 20) should come first
assert test_items[0]['issue_number'] == 20, f'expected 20 first, got {test_items[0]}'
assert test_items[0]['has_done_stages'] == True
assert test_items[1]['issue_number'] == 10
assert test_items[1]['has_done_stages'] == False
"
}
