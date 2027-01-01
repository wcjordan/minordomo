#!/usr/bin/env bats
# Tests for shared/publish-cloud-stages.py, using a real git remote and fake-gh.

load fake-gh

SCRIPT=""
MOCKS=""
REMOTE=""
INIT=""
WORK_BRANCH="claude/myrepo-test_epic-42-20240101000000"
EPIC_KEY="myrepo-test_epic-42"
FEATURE_BRANCH="feature/myrepo-test_epic-42"
COMPLETE_STAGE_CALLS=""
CLAIM_CALLS=""
NEEDS_INPUT_CALLS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/publish-cloud-stages.py"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"

    # --- Local bare git repo acting as the GitHub remote ---
    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    git init --bare "$REMOTE" -q

    INIT="$BATS_TEST_TMPDIR/init"
    git clone "$REMOTE" "$INIT" -q 2>/dev/null
    git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "Initial commit" -q
    git -C "$INIT" push origin HEAD:main -q 2>/dev/null

    # Feature branch with spec commit
    git -C "$INIT" checkout -b "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "Spec: add epic" -q
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    # Set up fake-gh with a cloud session record
    RECORD_BODY="Cloud worker session for $EPIC_KEY from stage 1.

<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->"

    setup_fake_gh "$(cat <<EOF
{
  "myrepo": {
    "issues": {
      "42": {
        "title": "Test Epic",
        "labels": ["stage-in-progress", "state:implementing"],
        "state": "open",
        "comments": [
          {
            "id": 1,
            "body": "Cloud worker session for $EPIC_KEY from stage 1.\n\n<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "2024-01-01T00:01:00Z"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "2024-01-01T00:00:00Z"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF
)"

    export GH_CLONE_REMOTE="$REMOTE"
    export GH_TOKEN="${GH_TOKEN:-test-token}"
    export ROOT_DOMAIN="minordomo.example.com"

    COMPLETE_STAGE_CALLS="$BATS_TEST_TMPDIR/complete-stage-calls.txt"
    CLAIM_CALLS="$BATS_TEST_TMPDIR/claim-calls.txt"
    NEEDS_INPUT_CALLS="$BATS_TEST_TMPDIR/needs-input-calls.txt"
    touch "$COMPLETE_STAGE_CALLS" "$CLAIM_CALLS" "$NEEDS_INPUT_CALLS"

    # Default: gh-checklist.sh mock — first-unchecked returns 1, count returns 2
    cat > "$MOCKS/gh-checklist.sh" <<'MOCK'
#!/usr/bin/env bash
case "$1" in
    first-unchecked) echo "${FIRST_UNCHECKED:-1}" ;;
    count) echo "${CHECKLIST_COUNT:-2}" ;;
    *) exit 1 ;;
esac
MOCK

    # Default: complete-stage.sh mock — tick succeeds, not all done
    cat > "$MOCKS/complete-stage.sh" <<MOCK
#!/usr/bin/env bash
echo "\$*" >> "$COMPLETE_STAGE_CALLS"
echo '{"pr_url": "https://github.com/wcjordan/myrepo/pull/1", "all_done": false}'
MOCK

    # Default: gh-claim-stage.sh mock
    cat > "$MOCKS/gh-claim-stage.sh" <<MOCK
#!/usr/bin/env bash
echo "\$*" >> "$CLAIM_CALLS"
MOCK

    # Default: apply-needs-input.sh mock
    cat > "$MOCKS/apply-needs-input.sh" <<MOCK
#!/usr/bin/env bash
echo "\$*" >> "$NEEDS_INPUT_CALLS"
MOCK

    # gh-verify-trusted-edit.sh (may be called transitively)
    cat > "$MOCKS/gh-verify-trusted-edit.sh" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

    chmod +x "$MOCKS"/*
    export PATH="$MOCKS:$PATH"
}

# Helper: create work branch from current feature branch tip and switch to it.
setup_work_branch() {
    local branch="${1:-$WORK_BRANCH}"
    git -C "$INIT" fetch origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout -b "$branch" "origin/$FEATURE_BRANCH" -q 2>/dev/null
}

# Helper: commit a stage on the current branch in INIT with an Epic-Stage trailer.
add_stage_commit() {
    local N="$1"
    local epic="${2:-$EPIC_KEY}"
    local file="${3:-stage${N}.txt}"
    echo "content $N" > "$INIT/$file"
    git -C "$INIT" add "$file"
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "$(printf "Implement stage %d\n\nEpic-Stage: %s/%d" "$N" "$epic" "$N")" -q
}

push_work_branch() {
    local branch="${1:-$WORK_BRANCH}"
    git -C "$INIT" push origin "$branch" -q 2>/dev/null
}

return_to_main() {
    git -C "$INIT" checkout main -q 2>/dev/null
}

run_script() {
    run python3 "$SCRIPT" myrepo main "$EPIC_KEY" 42
    echo "$output"
}

# Count commits on the feature branch that aren't the initial spec commit.
feature_staged_count() {
    local base
    base=$(git -C "$REMOTE" rev-list --max-parents=0 "$FEATURE_BRANCH")
    git -C "$REMOTE" rev-list --count "$base..$FEATURE_BRANCH" 2>/dev/null || echo 0
}

feature_latest_msg() {
    git -C "$REMOTE" log -1 --format=%s "$FEATURE_BRANCH"
}

feature_has_trailer() {
    local trailer="$1"
    git -C "$REMOTE" log --format=%B "$FEATURE_BRANCH" | grep -qF "$trailer"
}

# ---------------------------------------------------------------------------
# Dry run
# ---------------------------------------------------------------------------

@test "dry run: exits 0, no git clone, no complete-stage call" {
    MAJORDOMO_DRY_RUN=1 run_script
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry-run"* ]]
    # complete-stage not called
    [ ! -s "$COMPLETE_STAGE_CALLS" ]
    # no gh write calls
    ! grep -qE "(POST|PATCH|DELETE)" "$GH_CALLS"
}

# ---------------------------------------------------------------------------
# Work branch not yet created
# ---------------------------------------------------------------------------

@test "work branch doesn't exist: exits 0 without error" {
    # No work branch pushed — session hasn't started yet
    run_script
    [ "$status" -eq 0 ]
    [ ! -s "$COMPLETE_STAGE_CALLS" ]
}

# ---------------------------------------------------------------------------
# One stage published
# ---------------------------------------------------------------------------

@test "one stage: published via fast-forward, tick called, claim not released (more stages)" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    # Feature branch advanced by 1 commit
    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"

    # complete-stage called for stage 1
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # claim NOT released (more stages remaining: count=2, first-unchecked was 1)
    [ ! -s "$CLAIM_CALLS" ]
}

# ---------------------------------------------------------------------------
# Several stages in one run
# ---------------------------------------------------------------------------

@test "several stages: both published in one run" {
    setup_work_branch
    add_stage_commit 1
    add_stage_commit 2
    push_work_branch
    return_to_main

    # first-unchecked returns 1, count=2
    run_script
    [ "$status" -eq 0 ]

    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"
    feature_has_trailer "Epic-Stage: $EPIC_KEY/2"
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"
    grep -q "myrepo main $EPIC_KEY 42 2" "$COMPLETE_STAGE_CALLS"
}

# ---------------------------------------------------------------------------
# Last stage: moved to final review, claim released
# ---------------------------------------------------------------------------

@test "last stage: all_done true releases claim" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    # Only 1 stage in checklist, so stage 1 is the last
    export CHECKLIST_COUNT=1

    # Override complete-stage mock to return all_done: true
    cat > "$MOCKS/complete-stage.sh" <<MOCK
#!/usr/bin/env bash
echo "\$*" >> "$COMPLETE_STAGE_CALLS"
echo '{"pr_url": "https://github.com/wcjordan/myrepo/pull/1", "all_done": true}'
MOCK

    run_script
    [ "$status" -eq 0 ]

    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # claim released
    grep -q "release myrepo 42" "$CLAIM_CALLS"
}

# ---------------------------------------------------------------------------
# Feature branch gained a commit meanwhile (cherry-pick succeeds)
# ---------------------------------------------------------------------------

@test "feature branch gained a commit: stage cherry-picked after human commit" {
    # Commit on work branch
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    # Human commit pushed directly to feature branch (after work branch was created)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    echo "human fix" > "$INIT/human.txt"
    git -C "$INIT" add human.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "Human fix" -q
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    run_script
    [ "$status" -eq 0 ]

    # Stage 1 should be published (cherry-pick)
    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"

    # complete-stage called
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # needs-input NOT applied
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

@test "later stage published after a cherry-pick (two stages, human commit between them)" {
    # Both stages on work branch
    setup_work_branch
    add_stage_commit 1
    add_stage_commit 2
    push_work_branch
    return_to_main

    # Human commit on feature branch (conflicts FF for both stages)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    echo "human" > "$INIT/human.txt"
    git -C "$INIT" add human.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "Human fix" -q
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    run_script
    [ "$status" -eq 0 ]

    # Both stages published (cherry-picked)
    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"
    feature_has_trailer "Epic-Stage: $EPIC_KEY/2"
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Cherry-pick conflict: needs-input applied
# ---------------------------------------------------------------------------

@test "conflicting human commit: cherry-pick fails, needs-input applied" {
    # Stage commit modifies a file
    setup_work_branch
    echo "stage content" > "$INIT/conflict.txt"
    git -C "$INIT" add conflict.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "$(printf "Stage 1\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    push_work_branch
    return_to_main

    # Human commit modifies the same file
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    echo "human content" > "$INIT/conflict.txt"
    git -C "$INIT" add conflict.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "Human fix" -q
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    run_script
    [ "$status" -eq 0 ]

    # needs-input applied with reason and session URL
    grep -q "Cherry-pick conflict" "$NEEDS_INPUT_CALLS"
    grep -q "sess-abc" "$NEEDS_INPUT_CALLS"

    # No complete-stage call (stage not published)
    [ ! -s "$COMPLETE_STAGE_CALLS" ]
}

# ---------------------------------------------------------------------------
# Invalid trailers
# ---------------------------------------------------------------------------

@test "missing Epic-Stage trailer: needs-input applied after valid prefix" {
    setup_work_branch
    add_stage_commit 1
    # Commit without trailer
    echo "no trailer" > "$INIT/bad.txt"
    git -C "$INIT" add bad.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "Stage 2 without trailer" -q
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    # Stage 1 published (valid prefix)
    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # needs-input for invalid commit
    grep -q "0 Epic-Stage trailer" "$NEEDS_INPUT_CALLS"
}

@test "wrong-epic trailer: needs-input applied" {
    setup_work_branch
    add_stage_commit 1 "other-epic-99"  # wrong epic key
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    # Stage not published (wrong epic trailer = 0 trailers for our epic)
    ! feature_has_trailer "Epic-Stage: $EPIC_KEY/1"

    # needs-input applied
    [ -s "$NEEDS_INPUT_CALLS" ]
    grep -q "0 Epic-Stage trailer" "$NEEDS_INPUT_CALLS"
}

@test "out-of-order stage: needs-input applied" {
    setup_work_branch
    add_stage_commit 2  # stage 2 before stage 1
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    ! feature_has_trailer "Epic-Stage: $EPIC_KEY/2"
    grep -q "out of order" "$NEEDS_INPUT_CALLS"
}

@test "repeated stage: needs-input applied after first" {
    setup_work_branch
    add_stage_commit 1
    add_stage_commit 1 "$EPIC_KEY" "stage1dup.txt"  # repeat stage 1
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    # Stage 1 published once (first valid commit)
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # needs-input for the duplicate
    grep -q "repeat" "$NEEDS_INPUT_CALLS"
}

@test "merge commit: needs-input applied" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch

    # Create a merge commit on the work branch
    git -C "$INIT" checkout main -q 2>/dev/null
    echo "other" > "$INIT/other.txt"
    git -C "$INIT" add other.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "Other branch" -q
    git -C "$INIT" push origin main -q 2>/dev/null

    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" merge main -m "$(printf "Merge main\n\nEpic-Stage: %s/2" "$EPIC_KEY")" -q 2>/dev/null
    push_work_branch
    return_to_main

    run_script
    [ "$status" -eq 0 ]

    # Stage 1 published (valid)
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"

    # Merge commit rejected
    grep -q "merge commit" "$NEEDS_INPUT_CALLS"
}

# ---------------------------------------------------------------------------
# Run stopped after push but before tick
# ---------------------------------------------------------------------------

@test "run stopped after push but before tick: completes the tick for already-pushed stage" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    # Simulate: stage 1 commit is already on the feature branch but not ticked yet
    # (previous run pushed but crashed before complete-stage)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    echo "stage 1 content" > "$INIT/stage1.txt"
    git -C "$INIT" add stage1.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "$(printf "Implement stage 1\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    run_script
    [ "$status" -eq 0 ]

    # complete-stage called for stage 1 (to tick it)
    grep -q "myrepo main $EPIC_KEY 42 1" "$COMPLETE_STAGE_CALLS"
}

# ---------------------------------------------------------------------------
# Commits on old session's branch are ignored
# ---------------------------------------------------------------------------

@test "commits on old session's branch: ignored; only current branch published" {
    OLD_BRANCH="claude/$EPIC_KEY-20231201000000"
    NEW_BRANCH="claude/$EPIC_KEY-20240201000000"

    # Old branch with stage 1
    setup_work_branch "$OLD_BRANCH"
    add_stage_commit 1
    push_work_branch "$OLD_BRANCH"
    return_to_main

    # New branch (current) with stage 1 — same content
    setup_work_branch "$NEW_BRANCH"
    echo "new content" > "$INIT/stage1.txt"
    git -C "$INIT" add stage1.txt
    GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com \
        git -C "$INIT" commit -m "$(printf "Stage 1 new\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    push_work_branch "$NEW_BRANCH"
    return_to_main

    # Update fake-gh state: current record points to NEW_BRANCH
    # (two comments: old record with OLD_BRANCH, new record with NEW_BRANCH)
    cat > "$GH_STATE" <<EOF
{
  "myrepo": {
    "issues": {
      "42": {
        "title": "Test Epic",
        "labels": ["stage-in-progress", "state:implementing"],
        "state": "open",
        "comments": [
          {
            "id": 1,
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$OLD_BRANCH\", \"start_stage\": 1, \"session_url\": \"\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "2023-12-01T00:01:00Z"
          },
          {
            "id": 2,
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$NEW_BRANCH\", \"start_stage\": 1, \"session_url\": \"\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "2024-02-01T00:01:00Z"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "2024-01-01T00:00:00Z"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    run python3 "$SCRIPT" myrepo main "$EPIC_KEY" 42
    [ "$status" -eq 0 ]

    # New branch's stage 1 published
    feature_has_trailer "Epic-Stage: $EPIC_KEY/1"

    # The feature branch tip should have "Stage 1 new" (not the old branch's commit)
    [[ "$(feature_latest_msg)" == *"new"* ]]
}

# ---------------------------------------------------------------------------
# Network/GH error: exit 1, keep claim
# ---------------------------------------------------------------------------

@test "GH error reading session record: exits 1" {
    # Break the comments endpoint
    export GH_FAIL="issues/42/comments"

    run_script
    [ "$status" -eq 1 ]
    [ ! -s "$COMPLETE_STAGE_CALLS" ]
}
