#!/usr/bin/env bats
# Tests for shared/worker-error-exit.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    # Default gh mock: succeeds
    cat > "$MOCKS/gh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$MOCKS/gh"

    # Default gh-claim-stage.sh mock: succeeds
    cat > "$MOCKS/gh-claim-stage.sh" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"
}

@test "happy path: needs-input label applied, comment posted, claim released" {
    gh_edit_called="$BATS_TEST_TMPDIR/gh-edit-called"
    gh_comment_called="$BATS_TEST_TMPDIR/gh-comment-called"
    claim_release_called="$BATS_TEST_TMPDIR/claim-release-called"

    cat > "$MOCKS/gh" << EOF
#!/usr/bin/env bash
if [ "\$1" = "issue" ] && [ "\$2" = "edit" ]; then
    touch "$gh_edit_called"
elif [ "\$1" = "issue" ] && [ "\$2" = "comment" ]; then
    touch "$gh_comment_called"
fi
exit 0
EOF
    chmod +x "$MOCKS/gh"

    cat > "$MOCKS/gh-claim-stage.sh" << EOF
#!/usr/bin/env bash
[ "\$1" = "release" ] && touch "$claim_release_called"
exit 0
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42" "Worker failed at step 3"
    [ "$status" -eq 0 ]
    [ -f "$gh_edit_called" ]
    [ -f "$gh_comment_called" ]
    [ -f "$claim_release_called" ]
}

@test "gh issue edit fails: logged but continues" {
    gh_comment_called="$BATS_TEST_TMPDIR/gh-comment-called"
    claim_release_called="$BATS_TEST_TMPDIR/claim-release-called"

    cat > "$MOCKS/gh" << EOF
#!/usr/bin/env bash
if [ "\$1" = "issue" ] && [ "\$2" = "edit" ]; then
    exit 1  # fails
fi
[ "\$1" = "issue" ] && [ "\$2" = "comment" ] && touch "$gh_comment_called"
exit 0
EOF
    chmod +x "$MOCKS/gh"

    cat > "$MOCKS/gh-claim-stage.sh" << EOF
#!/usr/bin/env bash
touch "$claim_release_called"
exit 0
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42" "Worker failed"
    [ "$status" -eq 0 ]
    [ -f "$gh_comment_called" ]
    [ -f "$claim_release_called" ]
}

@test "gh comment fails: logged but continues with claim release" {
    claim_release_called="$BATS_TEST_TMPDIR/claim-release-called"

    cat > "$MOCKS/gh" << 'EOF'
#!/usr/bin/env bash
exit 1  # all gh calls fail
EOF
    chmod +x "$MOCKS/gh"

    cat > "$MOCKS/gh-claim-stage.sh" << EOF
#!/usr/bin/env bash
touch "$claim_release_called"
exit 0
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42" "Worker failed"
    [ "$status" -eq 0 ]
    [ -f "$claim_release_called" ]
}

@test "claim release fails: logged but exits 0 (best-effort)" {
    cat > "$MOCKS/gh-claim-stage.sh" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42" "Worker failed"
    [ "$status" -eq 0 ]
}

@test "missing argument: exits non-zero without calling gh" {
    cat > "$MOCKS/gh" << EOF
#!/usr/bin/env bash
touch "$BATS_TEST_TMPDIR/gh-was-called"
exit 0
EOF
    chmod +x "$MOCKS/gh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42"
    [ "$status" -ne 0 ]
    [ ! -f "$BATS_TEST_TMPDIR/gh-was-called" ]
}

@test "claim-stage.sh is called with 'release' action" {
    args_file="$BATS_TEST_TMPDIR/claim-args"
    cat > "$MOCKS/gh-claim-stage.sh" << EOF
#!/usr/bin/env bash
echo "\$*" > "$args_file"
exit 0
EOF
    chmod +x "$MOCKS/gh-claim-stage.sh"

    run "$REPO_ROOT/shared/worker-error-exit.sh" "myrepo" "42" "Worker failed"
    [ "$status" -eq 0 ]
    [ -f "$args_file" ]
    result=$(cat "$args_file")
    [[ "$result" == "release myrepo 42" ]]
}
