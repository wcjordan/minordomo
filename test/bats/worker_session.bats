#!/usr/bin/env bats
# Tests for shared/worker_session.py

load fake-gh

SCRIPT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/worker_session.py"

    # Timestamp helpers — all within 1 hour of "now" for freshness
    CLAIM_TS="2024-01-01T10:00:00Z"
    RECORD_BEFORE_TS="2024-01-01T09:59:00Z"  # record created before claim
    RECORD_AT_TS="2024-01-01T10:00:00Z"       # record created exactly at claim time
    RECORD_AFTER_TS="2024-01-01T10:01:00Z"    # record created after claim

    # Base state: one issue with a stage-in-progress claim
    BASE_STATE=$(cat <<EOF
{
  "minordomo": {
    "issues": {
      "99": {
        "title": "Test epic",
        "labels": ["stage-in-progress"],
        "comments": [],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "${CLAIM_TS}"}
        ]
      }
    }
  }
}
EOF
)
    setup_fake_gh "$BASE_STATE"
}

# ---------------------------------------------------------------------------
# parse_record: forged record from wcjordan — ignored
# ---------------------------------------------------------------------------

@test "owns-claim: forged record from wcjordan is ignored, exits 1 (Jenkins)" {
    # Add a comment from wcjordan (not the bot) with a valid-looking record line
    BODY='Hijack\n\n<!-- minordomo-worker-session: {"epic_key":"minordomo-test_epic-99","branch":"claude/x-20240101","start_stage":1,"session_url":"","status":"started"} -->'
    NEW_STATE=$(echo "$BASE_STATE" | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['minordomo']['issues']['99']['comments'] = [
    {'id': 1, 'body': 'Hijack\n\n<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/x-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"started\"} -->',
     'user': {'login': 'wcjordan'}, 'created_at': '${RECORD_AFTER_TS}'}
]
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# parse_record: malformed record — ignored
# ---------------------------------------------------------------------------

@test "owns-claim: malformed record from bot is ignored, exits 1 (Jenkins)" {
    NEW_STATE=$(echo "$BASE_STATE" | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['minordomo']['issues']['99']['comments'] = [
    {'id': 1, 'body': '<!-- minordomo-worker-session: not-valid-json -->',
     'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_AFTER_TS}'}
]
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# parse_record: record with status=failed is not the current record
# ---------------------------------------------------------------------------

@test "owns-claim: only a failed record exits 1 (Jenkins)" {
    NEW_STATE=$(echo "$BASE_STATE" | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['minordomo']['issues']['99']['comments'] = [
    {'id': 1,
     'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/x-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"failed\"} -->',
     'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_AFTER_TS}'}
]
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Several records: failed + started — newest non-failed is current
# ---------------------------------------------------------------------------

@test "owns-claim: newest non-failed record created after claim exits 0 (cloud)" {
    RECORD_TS1="2024-01-01T09:30:00Z"
    RECORD_TS2="2024-01-01T10:30:00Z"
    NEW_STATE=$(echo "$BASE_STATE" | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['minordomo']['issues']['99']['comments'] = [
    {'id': 1,
     'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/old-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"failed\"} -->',
     'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_TS1}'},
    {'id': 2,
     'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/new-20240101\",\"start_stage\":2,\"session_url\":\"\",\"status\":\"started\"} -->',
     'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_TS2}'}
]
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Jenkins claim made after an older cloud record — record_created_at < claim_ts
# ---------------------------------------------------------------------------

@test "owns-claim: Jenkins claim added after older cloud record exits 1 (Jenkins)" {
    # Record was created BEFORE the claim was added
    RECORD_BEFORE="2024-01-01T09:59:00Z"
    CLAIM_LATER="2024-01-01T10:00:00Z"
    NEW_STATE=$(python3 -c "
import json, sys
s = {
  'minordomo': {
    'issues': {
      '99': {
        'title': 'Test epic',
        'labels': ['stage-in-progress'],
        'comments': [
          {'id': 1,
           'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/x-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"started\"} -->',
           'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_BEFORE}'}
        ],
        'timeline': [
          {'event': 'labeled', 'label': {'name': 'stage-in-progress'}, 'created_at': '${CLAIM_LATER}'}
        ]
      }
    }
  }
}
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Cloud record created exactly at claim time — tie goes to cloud
# ---------------------------------------------------------------------------

@test "owns-claim: record created at same time as claim exits 0 (cloud)" {
    SAME_TS="2024-01-01T10:00:00Z"
    NEW_STATE=$(python3 -c "
import json, sys
s = {
  'minordomo': {
    'issues': {
      '99': {
        'title': 'Test epic',
        'labels': ['stage-in-progress'],
        'comments': [
          {'id': 1,
           'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/x-20240101\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"started\"} -->',
           'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${SAME_TS}'}
        ],
        'timeline': [
          {'event': 'labeled', 'label': {'name': 'stage-in-progress'}, 'created_at': '${SAME_TS}'}
        ]
      }
    }
  }
}
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# GitHub read failure — exits 2
# ---------------------------------------------------------------------------

@test "owns-claim: GitHub read failure exits 2" {
    export GH_FAIL="issues/99/comments"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 2 ]
}

# ---------------------------------------------------------------------------
# No record at all — exits 1 (Jenkins)
# ---------------------------------------------------------------------------

@test "owns-claim: no session records exits 1 (Jenkins)" {
    # BASE_STATE has no comments
    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Cloud record created after claim (positive case)
# ---------------------------------------------------------------------------

@test "owns-claim: cloud record created after claim exits 0 (cloud)" {
    NEW_STATE=$(echo "$BASE_STATE" | python3 -c "
import json, sys
s = json.load(sys.stdin)
s['minordomo']['issues']['99']['comments'] = [
    {'id': 1,
     'body': '<!-- minordomo-worker-session: {\"epic_key\":\"minordomo-test_epic-99\",\"branch\":\"claude/x-20240101101500\",\"start_stage\":1,\"session_url\":\"\",\"status\":\"started\"} -->',
     'user': {'login': 'jenkins-flipperkid[bot]'}, 'created_at': '${RECORD_AFTER_TS}'}
]
json.dump(s, sys.stdout)
")
    echo "$NEW_STATE" > "$GH_STATE"

    run python3 "$SCRIPT" owns-claim minordomo 99
    [ "$status" -eq 0 ]
}
