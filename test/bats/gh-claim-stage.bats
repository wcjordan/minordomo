#!/usr/bin/env bats
# Tests for shared/gh-claim-stage.sh
# gh-claim-stage.sh delegates to gh-state-label.sh (via full SCRIPT_DIR path),
# so we mock `gh` (the underlying CLI) rather than the helper script.

REPO_ROOT=""
MOCKS=""
SCRIPT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/gh-claim-stage.sh"
    export REPO_ROOT SCRIPT

    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    export MOCKS PATH="$MOCKS:$PATH"

    # Default gh mock: stage-in-progress label is NOT present (has exits 1).
    # Also handles set (POST) and remove (DELETE) calls successfully.
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
case "$1-$2" in
    api---method)
        # --method DELETE or POST: succeed
        touch "$MOCKS/gh-method-called-$3"
        exit 0
        ;;
    api-/repos*)
        # GET labels endpoint: return empty list (label not present)
        echo '[]'
        exit 0
        ;;
    api-/repos*)
        echo '[]'
        exit 0
        ;;
esac
# Fallthrough: succeed silently
exit 0
MOCK
    chmod +x "$MOCKS/gh"
}

# ---------------------------------------------------------------------------
# claim: not claimed — applies label
# ---------------------------------------------------------------------------

@test "claim: label not present — applies label and exits 0" {
    # gh returns empty labels list → has exits 1 → claim proceeds
    run "$SCRIPT" claim myrepo 42
    [ "$status" -eq 0 ]
    [ -f "$MOCKS/gh-method-called-POST" ]
}

# ---------------------------------------------------------------------------
# claim: already claimed — exits 1 without re-applying
# ---------------------------------------------------------------------------

@test "claim: label already present — exits 1 without calling set" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
case "$1-$2" in
    api---method)
        touch "$MOCKS/gh-method-called-$3"
        exit 0
        ;;
    api-/repos*)
        # Return stage-in-progress label present
        echo '[{"name":"stage-in-progress"}]'
        exit 0
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$SCRIPT" claim myrepo 42
    [ "$status" -eq 1 ]
    [ ! -f "$MOCKS/gh-method-called-POST" ]
}

# ---------------------------------------------------------------------------
# release: removes label
# ---------------------------------------------------------------------------

@test "release: removes the stage-in-progress label" {
    run "$SCRIPT" release myrepo 42
    [ "$status" -eq 0 ]
    [ -f "$MOCKS/gh-method-called-DELETE" ]
}

@test "release: swallows errors from remove (best-effort)" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
case "$1-$2" in
    api---method)
        exit 1
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$SCRIPT" release myrepo 42
    [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# is-claimed: delegates to gh-state-label.sh has
# ---------------------------------------------------------------------------

@test "is-claimed: label present — exits 0" {
    cat > "$MOCKS/gh" << 'MOCK'
#!/usr/bin/env bash
case "$1-$2" in
    api-/repos*)
        echo '[{"name":"stage-in-progress"}]'
        exit 0
        ;;
esac
exit 0
MOCK
    chmod +x "$MOCKS/gh"

    run "$SCRIPT" is-claimed myrepo 42
    [ "$status" -eq 0 ]
}

@test "is-claimed: label absent — exits 1" {
    run "$SCRIPT" is-claimed myrepo 42
    [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# Wrong usage
# ---------------------------------------------------------------------------

@test "wrong number of args: exits 2" {
    run "$SCRIPT" claim myrepo
    [ "$status" -eq 2 ]
}

@test "unknown action: exits 2" {
    run "$SCRIPT" bogus myrepo 42
    [ "$status" -eq 2 ]
}
