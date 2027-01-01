#!/usr/bin/env bats
# Tests for shared/check-heartbeat.sh

load fake-gh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    SCRIPT="$REPO_ROOT/shared/check-heartbeat.sh"
    export SCRIPT
}

fresh_heartbeat_state() {
    local ts
    ts="$(hours_ago 1)"
    cat << EOF
{
  "minordomo": {
    "issues": {
      "42": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "This issue is the sweep job heartbeat.\n\n<!-- heartbeat: ${ts} -->",
        "comments": []
      }
    }
  }
}
EOF
}

old_heartbeat_state() {
    local ts
    ts="$(hours_ago 12)"
    cat << EOF
{
  "minordomo": {
    "issues": {
      "42": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "This issue is the sweep job heartbeat.\n\n<!-- heartbeat: ${ts} -->",
        "comments": []
      }
    }
  }
}
EOF
}

@test "exits 0 when heartbeat is fresh" {
    setup_fake_gh "$(fresh_heartbeat_state)"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
}

@test "exits 1 when heartbeat is over 10 hours old" {
    setup_fake_gh "$(old_heartbeat_state)"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
}

@test "posts a comment when heartbeat is stale" {
    setup_fake_gh "$(old_heartbeat_state)"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    comment_count=$(gh_state '.minordomo.issues["42"].comments | length')
    [ "$comment_count" -eq 1 ]
}

@test "comment mentions the owner" {
    setup_fake_gh "$(old_heartbeat_state)"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    body=$(gh_state '.minordomo.issues["42"].comments[0].body')
    [[ "$body" == *"@wcjordan"* ]]
}

@test "does not post a second comment if github-actions[bot] already commented since heartbeat" {
    local ts
    ts="$(hours_ago 12)"
    local comment_ts
    comment_ts="$(hours_ago 6)"
    setup_fake_gh "$(cat << EOF
{
  "minordomo": {
    "issues": {
      "42": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "<!-- heartbeat: ${ts} -->",
        "comments": [
          {
            "id": 1,
            "body": "alert already sent",
            "user": {"login": "github-actions[bot]"},
            "created_at": "${comment_ts}"
          }
        ]
      }
    }
  }
}
EOF
)"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    comment_count=$(gh_state '.minordomo.issues["42"].comments | length')
    [ "$comment_count" -eq 1 ]
}

@test "posts a new comment for a new outage after a prior one" {
    local old_hb_ts
    old_hb_ts="$(hours_ago 2)"
    local old_comment_ts
    old_comment_ts="$(hours_ago 20)"
    local new_hb_ts
    new_hb_ts="$(hours_ago 12)"
    # Heartbeat was refreshed after the old comment, but is now stale again
    setup_fake_gh "$(cat << EOF
{
  "minordomo": {
    "issues": {
      "42": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "<!-- heartbeat: ${new_hb_ts} -->",
        "comments": [
          {
            "id": 1,
            "body": "prior outage alert",
            "user": {"login": "github-actions[bot]"},
            "created_at": "${old_comment_ts}"
          }
        ]
      }
    }
  }
}
EOF
)"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
    comment_count=$(gh_state '.minordomo.issues["42"].comments | length')
    [ "$comment_count" -eq 2 ]
}

@test "exits 1 when no heartbeat issue exists" {
    setup_fake_gh '{"minordomo":{"issues":{}}}'
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
}

@test "exits 1 when heartbeat timestamp is missing from body" {
    setup_fake_gh '{"minordomo":{"issues":{"42":{"title":"Pipeline heartbeat","user":"jenkins-flipperkid[bot]","state":"open","labels":["skip","pipeline-heartbeat"],"body":"No marker here","comments":[]}}}}'
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
}

@test "heartbeat issue with skip label is not ingested by list-new-issues" {
    local ts
    ts="$(hours_ago 1)"
    setup_fake_gh "$(cat << EOF
{
  "minordomo": {
    "issues": {
      "42": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "<!-- heartbeat: ${ts} -->"
      }
    }
  }
}
EOF
)"
    run bash "$REPO_ROOT/shared/list-new-issues.sh" minordomo
    [ "$status" -eq 0 ]
    result=$(echo "$output" | python3 -c "import json,sys; d=json.load(sys.stdin); print(len(d['issues']))")
    [ "$result" -eq 0 ]
}
