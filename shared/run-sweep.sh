#!/usr/bin/env bash
# Runs the full sweep: releases stale claims, then files pipeline-failure issues.
# On branches other than BASE_BRANCH, skips stale-claim release and uses --dry-run for filing.
# Exits non-zero if either step failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SWEEP_LOG_FILE:-/tmp/sweep-run.log}"

stale_exit=0
filing_exit=0

if [ "${BRANCH_NAME:-}" = "${BASE_BRANCH:-main}" ]; then
    "${SCRIPT_DIR}/sweep-stale-tasks.sh" || stale_exit=$?
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --log-file "${LOG_FILE}" || filing_exit=$?
else
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --dry-run --log-file "${LOG_FILE}" || filing_exit=$?
fi

if [ "${stale_exit}" -ne 0 ] || [ "${filing_exit}" -ne 0 ]; then
    exit 1
fi
