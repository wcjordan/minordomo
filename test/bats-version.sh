#!/usr/bin/env bash
# The bats version that `make test` uses in every environment. Meant to be sourced.
#
# To change it, set the new version and its commit, then run `make test`. Get the commit with:
#   git ls-remote https://github.com/bats-core/bats-core 'refs/tags/v<version>^{}'
# Keep the ^{}: without it, git prints the ID of the tag object instead of the commit.
#
# The names start with PINNED_ because bats sets BATS_* variables itself.
# shellcheck disable=SC2034  # used by the scripts that source this file

PINNED_BATS_VERSION=1.13.0
PINNED_BATS_COMMIT=3bca150ec86275d6d9d5a4fd7d48ab8b6c6f3d87
PINNED_BATS_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/minordomo/bats-$PINNED_BATS_COMMIT"
