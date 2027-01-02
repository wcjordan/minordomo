#!/usr/bin/env bats
# Structural tests for .github/workflows/ci.yml: when CI runs and what it cancels.

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    WORKFLOW="$REPO_ROOT/.github/workflows/ci.yml"
}

# Print the value of a Python expression over the loaded workflow `w` as JSON.
# PyYAML reads the key `on` as True.
workflow_value() {
    python3 - "$WORKFLOW" "$1" <<'PYEOF'
import json, sys, yaml

with open(sys.argv[1]) as f:
    w = yaml.safe_load(f)
print(json.dumps(eval(sys.argv[2]), sort_keys=True))
PYEOF
}

@test "ci.yml: pull_request is the only trigger" {
    run workflow_value 'list(w[True])'
    [ "$status" -eq 0 ]
    [ "$output" = '["pull_request"]' ]
}

@test "ci.yml: runs on opened, synchronize, reopened and ready_for_review" {
    run workflow_value 'sorted(w[True]["pull_request"]["types"])'
    [ "$status" -eq 0 ]
    [ "$output" = '["opened", "ready_for_review", "reopened", "synchronize"]' ]
}

@test "ci.yml: ignores only planning and research docs" {
    run workflow_value 'sorted(w[True]["pull_request"]["paths-ignore"])'
    [ "$status" -eq 0 ]
    [ "$output" = '["docs/planning/**", "docs/research/**"]' ]
}

@test "ci.yml: concurrency group is per PR and draft state" {
    run workflow_value 'w["concurrency"]["group"]'
    [ "$status" -eq 0 ]
    [ "$output" = '"ci-${{ github.event.pull_request.number }}-${{ github.event.pull_request.draft }}"' ]
}

@test "ci.yml: a newer run cancels the older one in its group" {
    run workflow_value 'w["concurrency"]["cancel-in-progress"]'
    [ "$status" -eq 0 ]
    [ "$output" = 'true' ]
}

@test "ci.yml: the test job is skipped for draft PRs" {
    run workflow_value 'w["jobs"]["test"]["if"]'
    [ "$status" -eq 0 ]
    [ "$output" = '"${{ !github.event.pull_request.draft }}"' ]
}
