#!/usr/bin/env bats
# Tests for shared/update-heartbeat.sh

load fake-gh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    SCRIPT="$REPO_ROOT/shared/update-heartbeat.sh"
    export SCRIPT

    setup_fake_gh '{"minordomo":{"issues":{}}}'
}

@test "creates a new heartbeat issue when none exists" {
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    n=$(gh_state '.minordomo.issues | keys | length')
    [ "$n" -eq 1 ]
}

@test "new issue has skip and pipeline-heartbeat labels" {
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    labels=$(gh_state '[.minordomo.issues[].labels[]] | sort | join(",")')
    [[ "$labels" == *"pipeline-heartbeat"* ]]
    [[ "$labels" == *"skip"* ]]
}

@test "new issue body contains heartbeat marker" {
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    body=$(gh_state '.minordomo.issues[].body')
    [[ "$body" == *"<!-- heartbeat:"* ]]
}

@test "does not create a second issue on subsequent runs" {
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    n=$(gh_state '.minordomo.issues | keys | length')
    [ "$n" -eq 1 ]
}

@test "updates existing heartbeat issue body" {
    # Set up an existing heartbeat issue filed by the app bot
    OLD_TIME="2000-01-01T00:00:00Z"
    setup_fake_gh "$(cat << EOF
{
  "minordomo": {
    "issues": {
      "1": {
        "title": "Pipeline heartbeat",
        "user": "jenkins-flipperkid[bot]",
        "state": "open",
        "labels": ["skip", "pipeline-heartbeat"],
        "body": "<!-- heartbeat: ${OLD_TIME} -->"
      }
    }
  }
}
EOF
)"
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    body=$(gh_state '.minordomo.issues["1"].body')
    [[ "$body" != *"${OLD_TIME}"* ]]
    [[ "$body" == *"<!-- heartbeat:"* ]]
}

@test "does nothing in dry run" {
    export MAJORDOMO_DRY_RUN=1
    run bash "$SCRIPT"
    [ "$status" -eq 0 ]
    n=$(gh_state '.minordomo.issues | keys | length')
    [ "$n" -eq 0 ]
}

@test "exits non-zero when gh api fails" {
    export GH_FAIL="issues"
    run bash "$SCRIPT"
    [ "$status" -ne 0 ]
}
