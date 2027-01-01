#!/usr/bin/env bash
# Install shellcheck, bats, and jq if any are missing.
# Supports brew (macOS) and apt-get as root (Linux). Never calls sudo.
# Exit non-zero if tools are missing and cannot be installed.
set -euo pipefail

missing=()
for cmd in shellcheck bats jq; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        missing+=("$cmd")
    fi
done

[ "${#missing[@]}" -eq 0 ] && exit 0

# Map command names to package names per package manager
pkg_brew() {
    case "$1" in bats) echo "bats-core" ;; *) echo "$1" ;; esac
}
pkg_apt() {
    case "$1" in bats) echo "bats" ;; *) echo "$1" ;; esac
}

if command -v brew >/dev/null 2>&1; then
    brew_pkgs=()
    for cmd in "${missing[@]}"; do
        brew_pkgs+=("$(pkg_brew "$cmd")")
    done
    brew install "${brew_pkgs[@]}"
    exit 0
fi

if command -v apt-get >/dev/null 2>&1 && [ "$(id -u)" -eq 0 ]; then
    apt_pkgs=()
    for cmd in "${missing[@]}"; do
        apt_pkgs+=("$(pkg_apt "$cmd")")
    done
    apt-get update
    apt-get install -y "${apt_pkgs[@]}"
    exit 0
fi

echo "Cannot install missing tools: ${missing[*]}" >&2
if command -v apt-get >/dev/null 2>&1; then
    apt_pkgs=()
    for cmd in "${missing[@]}"; do
        apt_pkgs+=("$(pkg_apt "$cmd")")
    done
    echo "Run as root: apt-get install -y ${apt_pkgs[*]}" >&2
else
    echo "Install them manually and re-run." >&2
fi
exit 1
