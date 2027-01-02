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

    # Real tools that the bats install needs. Look only in the system directories: cloud sessions
    # put a wrapper for rm first on PATH, and it needs the real rm to be on PATH after it.
    local tool
    for tool in dirname mkdir mktemp mv rm; do
        ln -s "$(PATH=/usr/bin:/bin type -P "$tool")" "$MOCKS/$tool"
    done

    # Keep the install inside the test's directory. PINNED_BATS_DIR depends on these.
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CACHE_HOME="$BATS_TEST_TMPDIR/cache"
    source "$REPO_ROOT/test/bats-version.sh"

    GIT_LOG="$BATS_TEST_TMPDIR/git-log"
    stub_git
}

# Stub git, so that nothing is downloaded. It logs its arguments to GIT_LOG, and "checkout"
# creates bin/bats in the directory given with -C.
# Usage: stub_git [failing subcommand] [commit that HEAD is at]
stub_git() {
    cat > "$MOCKS/git" << EOF
#!/bin/sh
echo "prompt=\$GIT_TERMINAL_PROMPT \$*" >> "$GIT_LOG"
[ "\$1" = "-C" ] || exit 99
[ "\$3" != "${1:-}" ] || exit 128
case "\$3" in
    checkout)
        mkdir "\$2/bin"
        printf '#!/bin/sh\necho "Bats $PINNED_BATS_VERSION"\n' > "\$2/bin/bats"
        /bin/chmod +x "\$2/bin/bats" ;;
    rev-parse) echo "${2:-$PINNED_BATS_COMMIT}" ;;
esac
exit 0
EOF
    chmod +x "$MOCKS/git"
}

# Stub a bats command that reports the given version.
stub_bats() {
    printf '#!/bin/sh\necho "Bats %s"\n' "$1" > "$MOCKS/bats"
    chmod +x "$MOCKS/bats"
}

assert_pinned_bats_installed() {
    [ -x "$PINNED_BATS_DIR/bin/bats" ]
    assert_no_temp_dirs
}

assert_nothing_installed() {
    [ ! -e "$PINNED_BATS_DIR" ]
    assert_no_temp_dirs
}

assert_no_temp_dirs() {
    [ -z "$(compgen -G "$PINNED_BATS_DIR.*")" ]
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
    stub_bats "$PINNED_BATS_VERSION"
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
    [ ! -f "$GIT_LOG" ]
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
    [ "$(cat "$brew_args")" = "install shellcheck jq" ]
    assert_pinned_bats_installed
}

@test "brew available: does not install bats with brew" {
    brew_args="$BATS_TEST_TMPDIR/brew-args"

    # bats and jq are missing
    stub_present shellcheck

    cat > "$MOCKS/brew" << EOF
#!/bin/sh
echo "\$@" >> "$brew_args"
exit 0
EOF
    chmod +x "$MOCKS/brew"

    run_script
    [ "$status" -eq 0 ]
    [ -f "$brew_args" ]
    [ "$(cat "$brew_args")" = "install jq" ]
    assert_pinned_bats_installed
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

@test "apt-get as root: does not install bats with apt-get" {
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

    # bats and jq are missing
    stub_present shellcheck

    run_script
    [ "$status" -eq 0 ]
    [ "$(grep "^install" "$apt_log")" = "install -y jq" ]
    assert_pinned_bats_installed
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
    [ "$(sed -n '2p' "$apt_log")" = "install -y shellcheck jq" ]
    assert_pinned_bats_installed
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
    # Only shellcheck is missing
    stub_bats "$PINNED_BATS_VERSION"
    stub_present jq

    cat > "$MOCKS/apt-get" << 'EOF'
#!/bin/sh
exit 0
EOF
    chmod +x "$MOCKS/apt-get"

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot install missing tools: shellcheck"* ]]
}

# ---------------------------------------------------------------------------
# Neither brew nor apt-get available
# ---------------------------------------------------------------------------

@test "neither available: exits non-zero and names missing tools" {
    # No brew, no apt-get, no tools in MOCKS — all missing
    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot install missing tools: shellcheck jq"* ]]
}

# ---------------------------------------------------------------------------
# bats
# ---------------------------------------------------------------------------

@test "bats missing: installs the pinned commit as non-root, without a package manager" {
    stub_present shellcheck
    stub_present jq

    run_script
    [ "$status" -eq 0 ]
    assert_pinned_bats_installed
    grep -q "^prompt=0 .* fetch .* https://github.com/bats-core/bats-core $PINNED_BATS_COMMIT\$" "$GIT_LOG"
}

@test "bats missing: installs in ~/.cache when XDG_CACHE_HOME is not set" {
    stub_present shellcheck
    stub_present jq
    unset XDG_CACHE_HOME

    run_script
    [ "$status" -eq 0 ]
    [ -x "$HOME/.cache/minordomo/bats-$PINNED_BATS_COMMIT/bin/bats" ]
}

@test "another bats version on PATH: installs the pinned one" {
    stub_present shellcheck
    stub_present jq
    # Starts with the pinned version, so this also checks that the match is exact.
    stub_bats "${PINNED_BATS_VERSION}1"

    run_script
    [ "$status" -eq 0 ]
    assert_pinned_bats_installed
}

@test "pinned bats already installed: does not call git" {
    stub_present shellcheck
    stub_present jq

    run_script
    [ "$status" -eq 0 ]
    [ -f "$GIT_LOG" ]
    rm "$GIT_LOG"

    run_script
    [ "$status" -eq 0 ]
    [ ! -f "$GIT_LOG" ]
}

@test "system bats is the pinned version: does not call git or install" {
    stub_present shellcheck
    stub_present jq
    stub_bats "$PINNED_BATS_VERSION"

    run_script
    [ "$status" -eq 0 ]
    [ ! -f "$GIT_LOG" ]
    assert_nothing_installed
}

@test "incomplete install: is replaced" {
    stub_present shellcheck
    stub_present jq
    mkdir -p "$PINNED_BATS_DIR"
    touch "$PINNED_BATS_DIR/leftover"

    run_script
    [ "$status" -eq 0 ]
    assert_pinned_bats_installed
    [ ! -e "$PINNED_BATS_DIR/leftover" ]
}

@test "git fetch fails: exits non-zero, names the version and commit, leaves nothing behind" {
    stub_present shellcheck
    stub_present jq
    stub_git fetch

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot install bats $PINNED_BATS_VERSION: git fetch failed"* ]]
    [[ "$output" == *"commit: $PINNED_BATS_COMMIT"* ]]
    [[ "$output" == *"network access to github.com"* ]]
    assert_nothing_installed
}

@test "downloaded commit differs: exits non-zero, names the version and commit, leaves nothing behind" {
    stub_present shellcheck
    stub_present jq
    stub_git "" 0000000000000000000000000000000000000000

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot install bats $PINNED_BATS_VERSION: the download is commit 0000"* ]]
    [[ "$output" == *"commit: $PINNED_BATS_COMMIT"* ]]
    assert_nothing_installed
}

@test "git missing: exits non-zero and says so" {
    stub_present shellcheck
    stub_present jq
    rm "$MOCKS/git"

    run_script
    [ "$status" -ne 0 ]
    [[ "$output" == *"git is not installed"* ]]
    [[ "$output" == *"$PINNED_BATS_COMMIT"* ]]
    assert_nothing_installed
}
