#!/usr/bin/env bats
# Tests for test/install-deps.sh

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    # Link bash so $() subshells work inside the restricted PATH.
    ln -s /bin/bash "$MOCKS/bash"

    # Default id stub returns non-root uid.
    cat > "$MOCKS/id" << 'EOF'
#!/bin/sh
[ "$1" = "-u" ] && echo "1000"; exit 0
EOF
    chmod +x "$MOCKS/id"
}

# Run install-deps.sh with only MOCKS on PATH, so real system tools
# (shellcheck, bats, jq, brew, apt-get) are invisible unless stubbed.
run_script() {
    run env PATH="$MOCKS" bash "$REPO_ROOT/test/install-deps.sh"
}

stub_present() {
    printf '#!/bin/sh\nexit 0\n' > "$MOCKS/$1"
    chmod +x "$MOCKS/$1"
}

# ---------------------------------------------------------------------------
# Nothing missing
# ---------------------------------------------------------------------------

@test "nothing missing: exits 0 without calling any package manager" {
    brew_called="$BATS_TEST_TMPDIR/brew-called"
    apt_called="$BATS_TEST_TMPDIR/apt-called"

    stub_present shellcheck
    stub_present bats
    stub_present jq

    cat > "$MOCKS/brew" << EOF
#!/bin/sh
touch "$brew_called"; exit 0
EOF
    chmod +x "$MOCKS/brew"

    cat > "$MOCKS/apt-get" << EOF
#!/bin/sh
touch "$apt_called"; exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -eq 0 ]
    [ ! -f "$brew_called" ]
    [ ! -f "$apt_called" ]
}

# ---------------------------------------------------------------------------
# brew available
# ---------------------------------------------------------------------------

@test "brew available: installs all missing tools in one brew call" {
    brew_args="$BATS_TEST_TMPDIR/brew-args"

    # No shellcheck/bats/jq stubs — all missing
    cat > "$MOCKS/brew" << EOF
#!/bin/sh
echo "\$@" >> "$brew_args"
exit 0
EOF
    chmod +x "$MOCKS/brew"

    run_script
    [ "$status" -eq 0 ]
    [ -f "$brew_args" ]
    [ "$(wc -l < "$brew_args")" -eq 1 ]
    first_line="$(head -1 "$brew_args")"
    [[ "$first_line" == *"shellcheck"* ]]
    [[ "$first_line" == *"bats-core"* ]]
    [[ "$first_line" == *"jq"* ]]
}

@test "brew available: maps bats to bats-core package" {
    brew_args="$BATS_TEST_TMPDIR/brew-args"

    # bats is present; shellcheck and jq are missing
    stub_present bats

    cat > "$MOCKS/brew" << EOF
#!/bin/sh
echo "\$@" >> "$brew_args"
exit 0
EOF
    chmod +x "$MOCKS/brew"

    run_script
    [ "$status" -eq 0 ]
    [ -f "$brew_args" ]
    ! grep -q "bats-core" "$brew_args"
    grep -q "shellcheck" "$brew_args"
    grep -q "jq" "$brew_args"
}

# ---------------------------------------------------------------------------
# apt-get as root
# ---------------------------------------------------------------------------

@test "apt-get as root: calls update before install" {
    apt_log="$BATS_TEST_TMPDIR/apt-log"

    cat > "$MOCKS/id" << 'EOF'
#!/bin/sh
[ "$1" = "-u" ] && echo "0"; exit 0
EOF
    chmod +x "$MOCKS/id"

    cat > "$MOCKS/apt-get" << EOF
#!/bin/sh
echo "\$@" >> "$apt_log"
exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -eq 0 ]
    [ -f "$apt_log" ]
    first_line="$(head -1 "$apt_log")"
    [ "$first_line" = "update" ]
    second_line="$(sed -n '2p' "$apt_log")"
    [[ "$second_line" == "install -y"* ]]
}

@test "apt-get as root: maps bats to bats package (not bats-core)" {
    apt_log="$BATS_TEST_TMPDIR/apt-log"

    cat > "$MOCKS/id" << 'EOF'
#!/bin/sh
[ "$1" = "-u" ] && echo "0"; exit 0
EOF
    chmod +x "$MOCKS/id"

    cat > "$MOCKS/apt-get" << EOF
#!/bin/sh
echo "\$@" >> "$apt_log"
exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    # Only bats is missing
    stub_present shellcheck
    stub_present jq

    run_script
    [ "$status" -eq 0 ]
    install_line="$(grep "^install" "$apt_log")"
    [[ "$install_line" == *"bats"* ]]
    ! grep -q "bats-core" "$apt_log"
}

@test "apt-get as root: installs all missing tools in one install call" {
    apt_log="$BATS_TEST_TMPDIR/apt-log"

    cat > "$MOCKS/id" << 'EOF'
#!/bin/sh
[ "$1" = "-u" ] && echo "0"; exit 0
EOF
    chmod +x "$MOCKS/id"

    cat > "$MOCKS/apt-get" << EOF
#!/bin/sh
echo "\$@" >> "$apt_log"
exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$apt_log")" -eq 2 ]
}

# ---------------------------------------------------------------------------
# apt-get available but not root
# ---------------------------------------------------------------------------

@test "apt-get as non-root: exits non-zero without calling apt-get" {
    apt_called="$BATS_TEST_TMPDIR/apt-called"

    # id returns non-root (already default in setup)
    cat > "$MOCKS/apt-get" << EOF
#!/bin/sh
touch "$apt_called"; exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -ne 0 ]
    [ ! -f "$apt_called" ]
}

@test "apt-get as non-root: error message names missing tools" {
    # Only bats is missing
    stub_present shellcheck
    stub_present jq

    cat > "$MOCKS/apt-get" << 'EOF'
#!/bin/sh
exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"bats"* ]]
}

# ---------------------------------------------------------------------------
# Neither brew nor apt-get available
# ---------------------------------------------------------------------------

@test "neither available: exits non-zero and names missing tools" {
    # No brew, no apt-get, no tools in MOCKS — all missing
    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"shellcheck"* ]] || [[ "$output" == *"bats"* ]] || [[ "$output" == *"jq"* ]]
}
