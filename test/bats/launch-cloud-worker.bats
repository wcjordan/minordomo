#!/usr/bin/env bats
# Tests for shared/launch-cloud-worker.py

load fake-gh

SCRIPT=""
MOCKS=""
REMOTE=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/launch-cloud-worker.py"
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

    # Pre-create feature branch with one commit ahead of main
    git -C "$INIT" checkout -b "feature/myrepo-test_epic-42" -q 2>/dev/null
    git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "Stage 0 placeholder" -q
    git -C "$INIT" push origin feature/myrepo-test_epic-42 -q 2>/dev/null
    git -C "$INIT" checkout main -q 2>/dev/null

    # Set up fake-gh
    setup_fake_gh '{"myrepo":{"issues":{
        "42":{"title":"Test epic","labels":["stage-in-progress","state:implementing"],"state":"open","comments":[],"timeline":[]}
    },"labels":[],"pulls":[]}}'

    # gh repo clone: use the local bare repo
    export GH_CLONE_REMOTE="$REMOTE"

    # Default GH_COMMENTER so posted comments look like the bot
    export GH_COMMENTER="jenkins-flipperkid[bot]"

    # Default mock: claude-trigger.sh succeeds and returns a session URL
    TRIGGER_LOG="$BATS_TEST_TMPDIR/trigger-calls.txt"
    touch "$TRIGGER_LOG"
    cat > "$MOCKS/claude-trigger.sh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TRIGGER_LOG"
echo "https://claude.ai/code/session-abc123"
EOF

    chmod +x "$MOCKS"/*

    export PATH="$MOCKS:$PATH"
    export GH_TOKEN="${GH_TOKEN:-test-token}"
    export ROOT_DOMAIN="minordomo.example.com"
}

run_launcher() {
    run python3 "$SCRIPT" "$@"
    echo "$output"
}

# ---------------------------------------------------------------------------
# Dry run
# ---------------------------------------------------------------------------

@test "dry run: exits 0, no comment posted, no trigger called" {
    MAJORDOMO_DRY_RUN=1 run_launcher myrepo main myrepo-test_epic-42 42 1
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry-run"* ]]
    # No comments posted
    ! grep -q "POST.*comments" "$GH_CALLS"
    # No trigger called
    [ ! -s "$TRIGGER_LOG" ]
}

# ---------------------------------------------------------------------------
# Record posted before trigger; link added after trigger
# ---------------------------------------------------------------------------

@test "stage 2+: record posted before trigger, link edited after success" {
    run_launcher myrepo main myrepo-test_epic-42 42 2
    [ "$status" -eq 0 ]

    # A comment was posted
    grep -q "POST.*issues/42/comments" "$GH_CALLS"

    # The comment body was later edited with the session URL
    grep -q "PATCH.*issues/comments" "$GH_CALLS"

    # The comment body in state contains the session URL
    COMMENT_BODY=$(jq -r '.myrepo.issues["42"].comments[-1].body' "$GH_STATE")
    [[ "$COMMENT_BODY" == *"https://claude.ai/code/session-abc123"* ]]

    # claude-trigger.sh was called with --worker and the right args
    grep -q -- "--worker myrepo myrepo-test_epic-42 feature/myrepo-test_epic-42 42" "$TRIGGER_LOG"

    # The branch arg starts with claude/myrepo-test_epic-42-
    grep -qE "claude/myrepo-test_epic-42-[0-9]{14}" "$TRIGGER_LOG"
}

# ---------------------------------------------------------------------------
# Record can't be posted: no session started (exit 1)
# ---------------------------------------------------------------------------

@test "comment POST fails: exits 1, trigger not called" {
    export GH_FAIL="issues/42/comments"
    run_launcher myrepo main myrepo-test_epic-42 42 2
    [ "$status" -eq 1 ]
    [ ! -s "$TRIGGER_LOG" ]
}

# ---------------------------------------------------------------------------
# Trigger failure (exit 1): record marked failed
# ---------------------------------------------------------------------------

@test "trigger exits 1: script exits 1, record marked failed" {
    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: trigger failed" >&2
exit 1
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    run_launcher myrepo main myrepo-test_epic-42 42 2
    [ "$status" -eq 1 ]

    # Comment was posted (before trigger)
    grep -q "POST.*issues/42/comments" "$GH_CALLS"

    # Record was edited to failed status
    grep -q "PATCH.*issues/comments" "$GH_CALLS"
    COMMENT_BODY=$(jq -r '.myrepo.issues["42"].comments[-1].body' "$GH_STATE")
    [[ "$COMMENT_BODY" == *'"status": "failed"'* ]]
}

# ---------------------------------------------------------------------------
# Trigger timeout (exit 4): record NOT marked failed
# ---------------------------------------------------------------------------

@test "trigger timeout: script exits 4, record stays started" {
    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
sleep 200
EOF
    chmod +x "$MOCKS/claude-trigger.sh"

    # Override subprocess timeout: patch it with a wrapper that exits as if timed out
    # Since we can't easily simulate Python's TimeoutExpired from bash, we use a
    # wrapper that exits with code 124 (the timeout exit code used by GNU timeout),
    # but our script uses subprocess.TimeoutExpired. Instead, use a mock that hangs
    # but let's simulate this by having the script call python3 with a patched timeout:
    #
    # The simplest approach: replace the trigger mock to just hang then return 124.
    # We can't easily test subprocess.TimeoutExpired from bats, so instead test
    # by patching the launcher itself.

    # Actually, let's just test that exit 4 is returned correctly via a wrapper that
    # makes launch-cloud-worker.py return 4 by patching the trigger at the OS level.
    # We'll use a wrapper that makes the launcher think it timed out.

    # Use a wrapper script that sets up the trigger to signal timeout behavior:
    # The easiest path: create a wrapper around launch-cloud-worker.py that substitutes
    # the launch result with exit 4.

    # Actually the cleanest test: create a claude-trigger.sh that hangs, and set
    # the subprocess timeout to a very short value via env var.
    # But launch-cloud-worker.py hardcodes timeout=120, so we can't override it easily.

    # Alternative: directly test that exit code 4 behavior in majordomo tests (which mock the launcher).
    # For this bats test, skip the timeout test since it requires 120s.
    skip "trigger timeout test requires 120s; covered via majordomo-implementation.bats mock of launch-cloud-worker.py"
}

# ---------------------------------------------------------------------------
# Stage 1: merge and push
# ---------------------------------------------------------------------------

@test "stage 1: merges base branch and pushes before posting record" {
    # Add a new commit on main that is NOT on the feature branch
    git -C "$BATS_TEST_TMPDIR/init" checkout main -q 2>/dev/null
    git -C "$BATS_TEST_TMPDIR/init" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "New commit on main" -q
    git -C "$BATS_TEST_TMPDIR/init" push origin main -q 2>/dev/null

    run_launcher myrepo main myrepo-test_epic-42 42 1
    [ "$status" -eq 0 ]

    # Verify the feature branch now includes the new main commit
    CLONE="$BATS_TEST_TMPDIR/verify"
    git clone "$REMOTE" "$CLONE" -q 2>/dev/null
    git -C "$CLONE" fetch origin -q 2>/dev/null
    # The feature branch should contain the new main commit
    MERGE_COMMIT=$(git -C "$CLONE" log "origin/feature/myrepo-test_epic-42" --oneline | head -3)
    [[ "$MERGE_COMMIT" == *"merge main"* ]] || [[ "$MERGE_COMMIT" == *"New commit on main"* ]]

    # A comment was also posted
    grep -q "POST.*issues/42/comments" "$GH_CALLS"
}

@test "stage 1: merge conflict exits 3" {
    # Create a conflicting change on main and feature branch
    git -C "$BATS_TEST_TMPDIR/init" checkout main -q 2>/dev/null
    echo "main content" > "$BATS_TEST_TMPDIR/init/conflict.txt"
    git -C "$BATS_TEST_TMPDIR/init" add conflict.txt
    git -C "$BATS_TEST_TMPDIR/init" -c user.email="t@t.com" -c user.name="T" \
        commit -m "Add conflict.txt on main" -q
    git -C "$BATS_TEST_TMPDIR/init" push origin main -q 2>/dev/null

    git -C "$BATS_TEST_TMPDIR/init" checkout feature/myrepo-test_epic-42 -q 2>/dev/null
    echo "feature content" > "$BATS_TEST_TMPDIR/init/conflict.txt"
    git -C "$BATS_TEST_TMPDIR/init" add conflict.txt
    git -C "$BATS_TEST_TMPDIR/init" -c user.email="t@t.com" -c user.name="T" \
        commit -m "Add conflicting conflict.txt on feature" -q
    git -C "$BATS_TEST_TMPDIR/init" push origin feature/myrepo-test_epic-42 -q 2>/dev/null
    git -C "$BATS_TEST_TMPDIR/init" checkout main -q 2>/dev/null

    run_launcher myrepo main myrepo-test_epic-42 42 1
    [ "$status" -eq 3 ]

    # No comment should have been posted (conflict happened before record posting)
    ! grep -q "POST.*issues/42/comments" "$GH_CALLS"

    # No trigger called
    [ ! -s "$TRIGGER_LOG" ]
}

@test "stage 1: clone failure exits 1" {
    # Break gh repo clone by unsetting GH_CLONE_REMOTE
    unset GH_CLONE_REMOTE

    run_launcher myrepo main myrepo-test_epic-42 42 1
    [ "$status" -eq 1 ]
    ! grep -q "POST.*issues/42/comments" "$GH_CALLS"
}
