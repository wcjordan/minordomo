#!/usr/bin/env bats
# Tests for shared/jenkins-get.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    TMP_DIR="$(mktemp -d)"
    export TMP_DIR
    export PATH="$TMP_DIR:$PATH"

    export JENKINS_USERNAME="test-user"
    export JENKINS_API_KEY="secret-key"
    export ROOT_DOMAIN="example.com"
}

teardown() {
    rm -rf "$TMP_DIR"
}

# ---------------------------------------------------------------------------
# Happy path
# ---------------------------------------------------------------------------

@test "jenkins-get: exits 0 and prints body when server returns 200" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
body_file=""
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && body_file="$arg"
    prev="$arg"
done
echo '{"allBuilds":[]}' > "$body_file"
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/majordomo/job/main/api/json"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"allBuilds"'* ]]
}

@test "jenkins-get: uses https scheme and correct host" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$TMP_DIR/curl_args"
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -eq 0 ]
    grep -q "https://jenkins.example.com/job/test/api/json" "$TMP_DIR/curl_args"
}

@test "jenkins-get: passes tree via -G --data-urlencode when provided" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$TMP_DIR/curl_args"
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json" "allBuilds[number]{0,10}"
    [ "$status" -eq 0 ]
    grep -q -- "-G" "$TMP_DIR/curl_args"
    grep -q "data-urlencode" "$TMP_DIR/curl_args"
    grep -q "allBuilds\[number\]{0,10}" "$TMP_DIR/curl_args"
}

@test "jenkins-get: does not use -G when no tree argument" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
echo "$@" >> "$TMP_DIR/curl_args"
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "200"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -eq 0 ]
    ! grep -q -- "-G" "$TMP_DIR/curl_args"
}

# ---------------------------------------------------------------------------
# Non-200 HTTP responses
# ---------------------------------------------------------------------------

@test "jenkins-get: exits non-zero when server returns 404" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "404"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/missing/api/json"
    [ "$status" -ne 0 ]
}

@test "jenkins-get: exits non-zero on non-200 status codes" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "503"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
}

# ---------------------------------------------------------------------------
# Curl failure
# ---------------------------------------------------------------------------

@test "jenkins-get: exits non-zero when curl itself fails" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
exit 7
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
    [[ "$output" == *"curl failed (exit 7)"* ]]
}

# ---------------------------------------------------------------------------
# Credentials must not appear in error messages
# ---------------------------------------------------------------------------

@test "jenkins-get: error message does not contain API key" {
    cat > "$TMP_DIR/curl" << 'EOF'
#!/usr/bin/env bash
for arg in "$@"; do
    [[ "$prev" == "-o" ]] && echo "" > "$arg"
    prev="$arg"
done
echo "401"
exit 0
EOF
    chmod +x "$TMP_DIR/curl"

    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
    [[ "$output" != *"secret-key"* ]]
}

# ---------------------------------------------------------------------------
# Missing environment variables
# ---------------------------------------------------------------------------

@test "jenkins-get: exits non-zero when JENKINS_USERNAME is not set" {
    unset JENKINS_USERNAME
    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
}

@test "jenkins-get: exits non-zero when JENKINS_API_KEY is not set" {
    unset JENKINS_API_KEY
    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
}

@test "jenkins-get: exits non-zero when ROOT_DOMAIN is not set" {
    unset ROOT_DOMAIN
    run "$REPO_ROOT/shared/jenkins-get.sh" "job/test/api/json"
    [ "$status" -ne 0 ]
}
