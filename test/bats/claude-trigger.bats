#!/usr/bin/env bats
# Tests for shared/claude-trigger.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT

    TMP_DIR="$(mktemp -d)"
    export TMP_DIR
    export PATH="$TMP_DIR:$PATH"

    export CLAUDE_ROUTINE_FIRE_URL_MINORDOMO="https://api.example.com/routines/fire"
    export CLAUDE_ROUTINE_TOKEN_MINORDOMO="test-token"
}

teardown() {
    rm -rf "$TMP_DIR"
}

# ---------------------------------------------------------------------------
# Happy path
# ---------------------------------------------------------------------------

@test "claude-trigger: happy path exits 0 and prints session URL on HTTP 200" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
# Write JSON body to output file (-o arg) and print HTTP status
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{"claude_code_session_url": "https://claude.ai/code/sessions/abc123"}' > "$i"
    fi
    prev="$i"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -eq 0 ]
    [[ "$output" == *"https://claude.ai/code/sessions/abc123"* ]]
}

@test "claude-trigger: sends bearer token, version and beta headers" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$TMP_DIR/curl_args"
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{"claude_code_session_url": "https://claude.ai/code/sessions/abc123"}' > "$i"
    fi
    prev="$i"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -eq 0 ]
    grep -q "Bearer test-token" "$TMP_DIR/curl_args"
    grep -q "anthropic-beta" "$TMP_DIR/curl_args"
    grep -q "anthropic-version: 2023-06-01" "$TMP_DIR/curl_args"
}

@test "claude-trigger: converts hyphenated repo name to env var" {
    export CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP="https://api.example.com/routines/fire-gcp"
    export CLAUDE_ROUTINE_TOKEN_GCP_SETUP="gcp-token"

    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$TMP_DIR/curl_args"
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{"claude_code_session_url": "https://claude.ai/code/sessions/gcp123"}' > "$i"
    fi
    prev="$i"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "gcp-setup" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -eq 0 ]
    grep -q "gcp-token" "$TMP_DIR/curl_args"
}

# ---------------------------------------------------------------------------
# HTTP non-200 response
# ---------------------------------------------------------------------------

@test "claude-trigger: exits non-zero on HTTP 401" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{"error": "unauthorized"}' > "$i"
    fi
    prev="$i"
done
echo "401"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
    [[ "$output" == *"401"* ]]
}

@test "claude-trigger: exits non-zero on HTTP 503" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{}' > "$i"
    fi
    prev="$i"
done
echo "503"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# curl itself fails
# ---------------------------------------------------------------------------

@test "claude-trigger: exits non-zero when curl itself fails" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# Missing environment variables
# ---------------------------------------------------------------------------

@test "claude-trigger: exits non-zero with descriptive error when FIRE_URL is not set" {
    unset CLAUDE_ROUTINE_FIRE_URL_MINORDOMO
    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
    [[ "$output" == *"CLAUDE_ROUTINE_FIRE_URL_MINORDOMO"* ]]
}

@test "claude-trigger: exits non-zero with descriptive error when TOKEN is not set" {
    unset CLAUDE_ROUTINE_TOKEN_MINORDOMO
    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
    [[ "$output" == *"CLAUDE_ROUTINE_TOKEN_MINORDOMO"* ]]
}

# ---------------------------------------------------------------------------
# Missing session URL in response
# ---------------------------------------------------------------------------

@test "claude-trigger: exits non-zero when response body lacks claude_code_session_url" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for i in "$@"; do
    if [ "$prev" = "-o" ]; then
        echo '{"status": "ok"}' > "$i"
    fi
    prev="$i"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/claude-trigger.sh" "minordomo" "minordomo-abc.1" "minordomo-abc" "feature/minordomo-abc" "42"
    [ "$status" -ne 0 ]
}
