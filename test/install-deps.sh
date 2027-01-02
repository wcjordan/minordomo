#!/usr/bin/env bash
# Install shellcheck and jq if missing, and the bats version set in test/bats-version.sh.
# For shellcheck and jq, supports brew (macOS) and apt-get as root (Linux).
# Fetches bats from GitHub into the user's cache directory and leaves any other installed version alone.
# Never calls sudo. Exit non-zero if tools are missing and cannot be installed.
set -euo pipefail

# shellcheck source=test/bats-version.sh
source "$(dirname "${BASH_SOURCE[0]}")/bats-version.sh"

BATS_REPO_URL="https://github.com/bats-core/bats-core"

# ---------------------------------------------------------------------------
# Packages: shellcheck and jq
# ---------------------------------------------------------------------------

install_packages() {
    local missing=() cmd
    for cmd in shellcheck jq; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    [ "${#missing[@]}" -eq 0 ] && return 0

    if command -v brew >/dev/null 2>&1; then
        brew install "${missing[@]}"
        return 0
    fi

    if command -v apt-get >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
        apt-get update
        apt-get install -y "${missing[@]}"
        return 0
    fi

    echo "Cannot install missing tools: ${missing[*]}" >&2
    if command -v apt-get >/dev/null 2>&1; then
        echo "Run as root: apt-get install -y ${missing[*]}" >&2
    else
        echo "Install them manually and re-run." >&2
    fi
    exit 1
}

# ---------------------------------------------------------------------------
# bats
# ---------------------------------------------------------------------------

bats_tmp=""
trap '[ -z "$bats_tmp" ] || rm -rf "$bats_tmp"' EXIT

bats_failed() {
    {
        echo "Cannot install bats $PINNED_BATS_VERSION: $1"
        echo "  commit: $PINNED_BATS_COMMIT"
        echo "  from:   $BATS_REPO_URL"
        echo "This needs git and network access to github.com."
    } >&2
    exit 1
}

install_bats() {
    local head

    [ -x "$PINNED_BATS_DIR/bin/bats" ] && return 0
    [ "$(bats --version 2>/dev/null || true)" = "Bats $PINNED_BATS_VERSION" ] && return 0

    command -v git >/dev/null 2>&1 || bats_failed "git is not installed"

    echo "Installing bats $PINNED_BATS_VERSION in $PINNED_BATS_DIR"
    mkdir -p "$(dirname "$PINNED_BATS_DIR")" || bats_failed "could not create the cache directory"
    bats_tmp="$(mktemp -d "$PINNED_BATS_DIR.XXXXXX")" || bats_failed "could not create a temporary directory"

    # Git hooks set these, and they would point git at the hook's repo.
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    export GIT_TERMINAL_PROMPT=0
    # Fetch the commit, not the tag, so that a moved tag can't change what runs.
    git -C "$bats_tmp" init -q || bats_failed "git init failed"
    git -C "$bats_tmp" fetch -q --depth 1 "$BATS_REPO_URL" "$PINNED_BATS_COMMIT" \
        || bats_failed "git fetch failed"
    git -C "$bats_tmp" checkout -q FETCH_HEAD || bats_failed "git checkout failed"
    head="$(git -C "$bats_tmp" rev-parse HEAD)" || bats_failed "git rev-parse failed"
    [ "$head" = "$PINNED_BATS_COMMIT" ] || bats_failed "the download is commit $head"

    rm -rf "$PINNED_BATS_DIR" || bats_failed "could not remove an incomplete install"
    mv "$bats_tmp" "$PINNED_BATS_DIR" || bats_failed "could not move it into place"
}

install_packages
install_bats
