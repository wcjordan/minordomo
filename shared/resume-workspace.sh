#!/usr/bin/env bash
# Restore the worker environment that setup-workspace.sh created, in a later Jenkins sh step.
# Source from the workspace root — do not execute directly. Leaves the shell in the target repo.
#
# Each sh step is a new shell, so nothing exported by bootstrap.sh survives into the next one.
# GH_TOKEN is derived again from the credential bound around the current step: GitHub App tokens
# expire after an hour, so a token from an earlier step may no longer work.
#
# Requires: ROOT_DOMAIN, GH_APP_PSW env vars, and .worker-env.sh written by setup-workspace.sh

set -euo pipefail

source shared/setup-env.sh
# shellcheck source=/dev/null  # written at runtime
source ./.worker-env.sh
cd "${REPO}"
