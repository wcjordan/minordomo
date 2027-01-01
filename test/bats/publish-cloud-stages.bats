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

# ---------------------------------------------------------------------------
# Stalled session: needs-input is currently set (case 1) — do nothing
# ---------------------------------------------------------------------------

run_script_with_stalled_args() {
    run python3 "$SCRIPT" myrepo main "$EPIC_KEY" 42 --stalled-hours 3 --max-attempts 2
    echo "$output"
}

@test "stalled: needs-input currently set — claim kept, no comment posted" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    # Mark the issue with needs-input and add it to the timeline
    OLD_TS="$(hours_ago 5)"
    cat > "$GH_STATE" <<EOF
{
  "myrepo": {
    "issues": {
      "42": {
        "title": "Test Epic",
        "labels": ["stage-in-progress", "state:implementing", "needs-input"],
        "state": "open",
        "comments": [
          {
            "id": 1,
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLD_TS"},
          {"event": "labeled", "label": {"name": "needs-input"}, "created_at": "$OLD_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # Claim not released
    [ ! -s "$CLAIM_CALLS" ]
    # No stalled comment posted (only gh api POST via needs-input mock)
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: needs-input answered on the issue (case 2) — release claim
# ---------------------------------------------------------------------------

@test "stalled: needs-input added after last activity then removed — claim released" {
    # Stage 1 was already published (on feature branch) at OLD_TS.
    # The work branch tip is also that old commit — no new commits to publish.
    # needs-input was added at OLD_TS and removed later.
    # last_activity = OLD_TS → case 2 triggers → release claim.
    OLD_TS="$(hours_ago 5)"
    REMOVED_TS="$(hours_ago 1)"

    # Create work branch with a stage-1 commit at OLD_TS
    setup_work_branch
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty \
        -m "$(printf "Stage 1\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    git -C "$INIT" push origin "$WORK_BRANCH" -q 2>/dev/null

    # Advance feature branch to include that same commit (stage 1 already published)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" merge --ff-only "$WORK_BRANCH" -q 2>/dev/null
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    # first-unchecked is now 2 (stage 1 was ticked)
    export FIRST_UNCHECKED=2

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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLD_TS"},
          {"event": "labeled", "label": {"name": "needs-input"}, "created_at": "$OLD_TS"},
          {"event": "unlabeled", "label": {"name": "needs-input"}, "created_at": "$REMOVED_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # Claim released (case 2: needs-input was added after last activity and removed)
    grep -q "release myrepo 42" "$CLAIM_CALLS"
    # No needs-input applied
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: session working (case 4) — do nothing
# ---------------------------------------------------------------------------

@test "stalled: recent activity — claim kept (session still working)" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    # The work branch has a recent commit (setup just ran), no needs-input
    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # No claim release, no needs-input
    [ ! -s "$CLAIM_CALLS" ]
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: first stall on a stage (case 3 < max_attempts) — release and comment
# ---------------------------------------------------------------------------

@test "stalled: first stall (1 of 2 attempts) — claim released with comment" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    OLD_TS="$(hours_ago 5)"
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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLD_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    # Force old timestamp on the work branch commit
    git -C "$REMOTE" update-ref "refs/heads/$WORK_BRANCH" \
        "$(git -C "$REMOTE" rev-list -1 "$WORK_BRANCH")" 2>/dev/null || true
    # Rewrite the branch timestamp via init repo
    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty --amend --no-edit -q 2>/dev/null
    git -C "$INIT" push origin "$WORK_BRANCH" --force -q 2>/dev/null
    return_to_main

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # Claim released
    grep -q "release myrepo 42" "$CLAIM_CALLS"
    # No needs-input label applied
    [ ! -s "$NEEDS_INPUT_CALLS" ]
    # A comment was posted (via gh api POST)
    grep -qE "POST.*issues/42/comments" "$GH_CALLS"
    # The comment mentions stage 1 and the session URL
    gh_state '.myrepo.issues["42"].comments[-1].body' | grep -q "stage 1"
    gh_state '.myrepo.issues["42"].comments[-1].body' | grep -q "sess-abc"
}

# ---------------------------------------------------------------------------
# Stalled: second stall on same stage (case 3 >= max_attempts) — needs-input
# ---------------------------------------------------------------------------

@test "stalled: second stall on same stage — needs-input applied" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    OLD_TS="$(hours_ago 5)"
    OLDER_TS="$(hours_ago 10)"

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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"claude/$EPIC_KEY-20240101000000\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-old\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLDER_TS"
          },
          {
            "id": 2,
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLDER_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    # Force old timestamp on the work branch commit
    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty --amend --no-edit -q 2>/dev/null
    git -C "$INIT" push origin "$WORK_BRANCH" --force -q 2>/dev/null
    return_to_main

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # needs-input applied
    grep -q "myrepo 42" "$NEEDS_INPUT_CALLS"
    # The message mentions count and session URL
    grep -q "sess-abc" "$NEEDS_INPUT_CALLS"
}

# ---------------------------------------------------------------------------
# Stalled: removing needs-input after max_attempts allows new attempts
# ---------------------------------------------------------------------------

@test "stalled: needs-input removed after max_attempts — new attempt allowed" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    OLD_TS="$(hours_ago 5)"
    OLDER_TS="$(hours_ago 10)"
    REMOVED_TS="$(hours_ago 2)"

    # Two previous sessions that stalled + needs-input was set then removed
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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"claude/$EPIC_KEY-20231201000000\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-1\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLDER_TS"
          },
          {
            "id": 2,
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLDER_TS"},
          {"event": "labeled", "label": {"name": "needs-input"}, "created_at": "$OLDER_TS"},
          {"event": "unlabeled", "label": {"name": "needs-input"}, "created_at": "$REMOVED_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    # Force old timestamp
    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty --amend --no-edit -q 2>/dev/null
    git -C "$INIT" push origin "$WORK_BRANCH" --force -q 2>/dev/null
    return_to_main

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # The two sessions were BEFORE needs-input was removed (REMOVED_TS).
    # Since records created before REMOVED_TS don't count, count = 0 < max_attempts.
    # So: release claim with comment (not needs-input).
    grep -q "release myrepo 42" "$CLAIM_CALLS"
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: question answered in the session (case 4 — session still working)
# ---------------------------------------------------------------------------

@test "stalled: needs-input added then later stage published then removed — claim kept" {
    # Stage 1 was published after needs-input was added.
    # Stage 2 is on the work branch with a recent commit (session still working).
    # Human then removed needs-input.
    # last_activity = recent commit of stage 2 → AFTER last_added_at → case 2 fails.
    # Recent activity → case 3 fails (not stalled).
    # → Case 4: do nothing (claim kept).

    OLDEST_TS="$(hours_ago 3)"   # record created
    OLDER_TS="$(hours_ago 2)"    # needs-input added
    REMOVED_TS="$(hours_ago 0.5)" # needs-input removed

    # Create work branch, add stage 1 at OLDER_TS
    setup_work_branch
    GIT_COMMITTER_DATE="$OLDER_TS" GIT_AUTHOR_DATE="$OLDER_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty \
        -m "$(printf "Stage 1\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    git -C "$INIT" push origin "$WORK_BRANCH" -q 2>/dev/null

    # Advance feature branch to include stage 1 (already published)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" merge --ff-only "$WORK_BRANCH" -q 2>/dev/null
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null

    # Switch back to work branch, add stage 2 with current (recent) timestamp
    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    add_stage_commit 2
    git -C "$INIT" push origin "$WORK_BRANCH" -q 2>/dev/null

    git -C "$INIT" checkout main -q 2>/dev/null

    # first-unchecked is 2 (stage 1 already ticked)
    export FIRST_UNCHECKED=2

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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLDEST_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLDEST_TS"},
          {"event": "labeled", "label": {"name": "needs-input"}, "created_at": "$OLDER_TS"},
          {"event": "unlabeled", "label": {"name": "needs-input"}, "created_at": "$REMOVED_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # Stage 2 is published from the work branch
    feature_has_trailer "Epic-Stage: $EPIC_KEY/2"

    # After publishing stage 2, stages_remain=True; stalled check runs.
    # latest_commit_time = recent (stage 2 commit timestamp) → not stalled.
    # Case 4: session still working — no claim release, no needs-input.
    [ ! -s "$CLAIM_CALLS" ]
    [ ! -s "$NEEDS_INPUT_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: GH timeline read error — exits 1 (claim kept)
# ---------------------------------------------------------------------------

@test "stalled: GH error reading labels — exits 1, claim kept" {
    setup_work_branch
    add_stage_commit 1
    push_work_branch
    return_to_main

    OLD_TS="$(hours_ago 5)"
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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLD_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    # Force old timestamp on work branch
    git -C "$INIT" checkout "$WORK_BRANCH" -q 2>/dev/null
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty --amend --no-edit -q 2>/dev/null
    git -C "$INIT" push origin "$WORK_BRANCH" --force -q 2>/dev/null
    return_to_main

    # Break the labels endpoint (used by needs_input_timeline)
    export GH_FAIL="issues/42/labels"

    run_script_with_stalled_args
    [ "$status" -eq 1 ]
    # Claim not released
    [ ! -s "$CLAIM_CALLS" ]
}

# ---------------------------------------------------------------------------
# Stalled: session stopped after publishing stage 2 — new session starts at 3
# ---------------------------------------------------------------------------

@test "stalled: stopped after publishing stage 2 — claim released, next stage is 3" {
    # Stages 1 and 2 already published (on feature branch).
    # Work branch tip has stage 2 commit at OLD_TS with no stage 3 commit.
    # Session is stalled (3-stage checklist, stages 1-2 ticked, stage 3 not yet committed).
    OLD_TS="$(hours_ago 5)"

    # Create work branch with stages 1 and 2 at OLD_TS
    setup_work_branch
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty \
        -m "$(printf "Stage 1\n\nEpic-Stage: %s/1" "$EPIC_KEY")" -q
    GIT_COMMITTER_DATE="$OLD_TS" GIT_AUTHOR_DATE="$OLD_TS" \
        git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty \
        -m "$(printf "Stage 2\n\nEpic-Stage: %s/2" "$EPIC_KEY")" -q
    git -C "$INIT" push origin "$WORK_BRANCH" -q 2>/dev/null

    # Advance feature branch to include stages 1 and 2 (already published)
    git -C "$INIT" checkout "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" merge --ff-only "$WORK_BRANCH" -q 2>/dev/null
    git -C "$INIT" push origin "$FEATURE_BRANCH" -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    # first-unchecked is 3 (stages 1 and 2 already published)
    export FIRST_UNCHECKED=3
    export CHECKLIST_COUNT=3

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
            "body": "<!-- minordomo-worker-session: {\"epic_key\": \"$EPIC_KEY\", \"branch\": \"$WORK_BRANCH\", \"start_stage\": 1, \"session_url\": \"https://claude.ai/code/sess-abc\", \"status\": \"started\"} -->",
            "user": {"login": "jenkins-flipperkid[bot]"},
            "created_at": "$OLD_TS"
          }
        ],
        "timeline": [
          {"event": "labeled", "label": {"name": "stage-in-progress"}, "created_at": "$OLD_TS"}
        ]
      }
    },
    "labels": [],
    "pulls": []
  }
}
EOF

    run_script_with_stalled_args
    [ "$status" -eq 0 ]

    # Claim released so a new session starts at stage 3
    grep -q "release myrepo 42" "$CLAIM_CALLS"
    # A comment was posted mentioning stage 3
    gh_state '.myrepo.issues["42"].comments[-1].body' | grep -q "stage 3"
}
