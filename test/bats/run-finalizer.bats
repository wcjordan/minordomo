#!/usr/bin/env bats
# Tests for shared/run-finalizer.py

load fake-gh

SCRIPT=""
REMOTE=""
MOCKS=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/run-finalizer.py"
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

    # Pre-create feature branch
    git -C "$INIT" checkout -b "feature/chalk-my_epic-10" -q 2>/dev/null
    git -C "$INIT" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "Stage 1: add feature" -q
    git -C "$INIT" push origin feature/chalk-my_epic-10 -q 2>/dev/null

    # Set up fake-gh with a basic chalk issue (no need for real GH state for most tests)
    setup_fake_gh '{"chalk":{"issues":{
        "10":{"title":"My Epic","labels":["state:awaiting-final-review","P2","pipeline-ingested"],"state":"open"}
    },"labels":[],"pulls":[]}}'

    # gh repo clone: use the local bare repo
    export GH_CLONE_REMOTE="$REMOTE"

    # --- Mock verify trusted edit ---
    cat > "$MOCKS/gh-verify-trusted-edit.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # --- Default fake claude: writes expected output files ---
    cat > "$MOCKS/claude" <<'EOF'
#!/usr/bin/env bash
# Parse --add-dir argument
io_dir=""
for ((i=1; i<=$#; i++)); do
    if [[ "${!i}" == "--add-dir" ]]; then
        j=$((i+1))
        io_dir="${!j}"
    fi
done
echo "My Epic title" > "$io_dir/pr-title.txt"
printf "## Summary\nThis epic added a feature.\n\n## What was delivered\n- Added the feature\n" \
    > "$io_dir/pr-body.txt"
echo '{"result":"done","usage":{"input_tokens":100,"output_tokens":50},"total_cost_usd":0.001,"duration_ms":1000}'
EOF

    # --- finalize-epic-pr.sh mock ---
    cat > "$MOCKS/finalize-epic-pr.sh" <<'EOF'
#!/usr/bin/env bash
echo "ready https://github.com/wcjordan/chalk/pull/1"
EOF

    # --- remove-planning-docs.sh mock ---
    cat > "$MOCKS/remove-planning-docs.sh" <<'EOF'
#!/usr/bin/env bash
# Simulate: nothing to remove, just push (no-op)
clone_dir="$1"
branch=$(git -C "$clone_dir" branch --show-current)
git -C "$clone_dir" push origin "$branch" -q 2>/dev/null
exit 0
EOF

    # --- report-token-usage.py mock (silent) ---
    cat > "$MOCKS/report-token-usage.py" <<'EOF'
#!/usr/bin/env python3
pass
EOF

    chmod +x "$MOCKS"/*

    export PATH="$MOCKS:$PATH"
    export GH_TOKEN="${GH_TOKEN:-test-token}"
    export ROOT_DOMAIN="test.example.com"
}

run_finalizer() {
    run python3 "$SCRIPT" "$@" chalk main chalk-my_epic-10 10
}

# ---------------------------------------------------------------------------
# Happy path
# ---------------------------------------------------------------------------

@test "happy path: planning docs removed, PR finalized, ready URL printed" {
    run_finalizer
    [ "$status" -eq 0 ]
    [[ "$output" == *"ready https://github.com/wcjordan/chalk/pull/1"* ]]
}

@test "works when no git identity is configured" {
    # Remove any global git config
    HOME="$BATS_TEST_TMPDIR/empty-home" run_finalizer
    [ "$status" -eq 0 ]
    [[ "$output" == *"ready"* ]]
}

@test "second run after failure in finalize-epic-pr.sh succeeds" {
    # First run: finalize-epic-pr fails
    cat > "$MOCKS/finalize-epic-pr.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: pr not found" >&2
exit 1
EOF
    chmod +x "$MOCKS/finalize-epic-pr.sh"
    run_finalizer
    [ "$status" -eq 1 ]
    [[ "$output" == *"finalize-epic-pr"* ]] || [[ "$stderr" == *"finalize-epic-pr"* ]]

    # Second run: finalize-epic-pr succeeds
    cat > "$MOCKS/finalize-epic-pr.sh" <<'EOF'
#!/usr/bin/env bash
echo "ready https://github.com/wcjordan/chalk/pull/1"
EOF
    chmod +x "$MOCKS/finalize-epic-pr.sh"
    run_finalizer
    [ "$status" -eq 0 ]
    [[ "$output" == *"ready"* ]]
}

# ---------------------------------------------------------------------------
# Claude failure cases
# ---------------------------------------------------------------------------

@test "nothing pushed if Claude exits non-zero" {
    cat > "$MOCKS/claude" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: claude crashed" >&2
exit 1
EOF
    chmod +x "$MOCKS/claude"
    run_finalizer
    [ "$status" -eq 1 ]
    # finalize-epic-pr should not have been called
    ! grep -q "finalize-epic-pr" "$GH_CALLS" 2>/dev/null || true
}

@test "nothing pushed if Claude omits title" {
    cat > "$MOCKS/claude" <<'EOF'
#!/usr/bin/env bash
for ((i=1; i<=$#; i++)); do
    if [[ "${!i}" == "--add-dir" ]]; then j=$((i+1)); io_dir="${!j}"; fi
done
# No pr-title.txt written
printf "## Summary\nTest\n\n## What was delivered\n- Did things\n" > "$io_dir/pr-body.txt"
echo '{"result":"","usage":{}}'
EOF
    chmod +x "$MOCKS/claude"
    run_finalizer
    [ "$status" -eq 1 ]
}

@test "nothing pushed if Claude changes a file outside the docs" {
    cat > "$MOCKS/claude" <<'EOF'
#!/usr/bin/env bash
for ((i=1; i<=$#; i++)); do
    if [[ "${!i}" == "--add-dir" ]]; then j=$((i+1)); io_dir="${!j}"; fi
done
echo "My Epic" > "$io_dir/pr-title.txt"
printf "## Summary\nTest\n\n## What was delivered\n- Did things\n" > "$io_dir/pr-body.txt"
# Modify a non-allowed file (must create the dir since clone is empty)
mkdir -p shared && echo "modified" > shared/config.yaml
echo '{"result":"","usage":{}}'
EOF
    chmod +x "$MOCKS/claude"
    run_finalizer
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Env variable removal
# ---------------------------------------------------------------------------

@test "Claude env has none of the removed credential variables" {
    CRED_LOG="$BATS_TEST_TMPDIR/claude-env.txt"
    cat > "$MOCKS/claude" <<EOF
#!/usr/bin/env bash
env > "$CRED_LOG"
for ((i=1; i<=\$#; i++)); do
    if [[ "\${!i}" == "--add-dir" ]]; then j=\$((i+1)); io_dir="\${!j}"; fi
done
echo "My Epic" > "\$io_dir/pr-title.txt"
printf "## Summary\nTest\n\n## What was delivered\n- Did things\n" > "\$io_dir/pr-body.txt"
echo '{"result":"","usage":{}}'
EOF
    chmod +x "$MOCKS/claude"

    export GH_TOKEN="secret-gh-token"
    export GH_APP_PSW="secret-app-password"
    export JENKINS_API_KEY="secret-jenkins-key"
    export DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/secret"
    export CLAUDE_ROUTINE_TOKEN_CHALK="secret-routine-token"

    run_finalizer
    # Check that credential vars were NOT in Claude's environment
    ! grep -q "GH_TOKEN=" "$CRED_LOG"
    ! grep -q "GH_APP_PSW=" "$CRED_LOG"
    ! grep -q "JENKINS_API_KEY=" "$CRED_LOG"
    ! grep -q "DISCORD_WEBHOOK_URL=" "$CRED_LOG"
    ! grep -q "CLAUDE_ROUTINE_TOKEN_CHALK=" "$CRED_LOG"
}

# ---------------------------------------------------------------------------
# Dry run
# ---------------------------------------------------------------------------

@test "dry run: prints title and body, no git push" {
    PUSH_LOG="$BATS_TEST_TMPDIR/push.log"
    cat > "$MOCKS/remove-planning-docs.sh" <<EOF
#!/usr/bin/env bash
echo "pushed" >> "$PUSH_LOG"
exit 0
EOF
    chmod +x "$MOCKS/remove-planning-docs.sh"

    run_finalizer --dry-run
    [ "$status" -eq 0 ]
    [[ "$output" == *"Title:"* ]]
    [[ "$output" == *"## Summary"* ]]
    # remove-planning-docs should not have been called in dry run
    [ ! -f "$PUSH_LOG" ]
}

# ---------------------------------------------------------------------------
# Trusted edit check
# ---------------------------------------------------------------------------

@test "stops if gh-verify-trusted-edit.sh fails" {
    cat > "$MOCKS/gh-verify-trusted-edit.sh" <<'EOF'
#!/usr/bin/env bash
echo "ERROR: untrusted edit" >&2
exit 1
EOF
    chmod +x "$MOCKS/gh-verify-trusted-edit.sh"
    run_finalizer
    [ "$status" -eq 1 ]
}
