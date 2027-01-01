#!/usr/bin/env bash
# Runs the full sweep: releases stale claims, files pipeline-failure issues, updates heartbeat.
# On branches other than BASE_BRANCH, skips stale-claim release, uses --dry-run for filing,
# and skips the heartbeat update.
# Exits non-zero if any step failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SWEEP_LOG_FILE:-/tmp/sweep-run.log}"

stale_exit=0
filing_exit=0
heartbeat_exit=0

if [ "${BRANCH_NAME:-}" = "${BASE_BRANCH:-main}" ]; then
    "${SCRIPT_DIR}/sweep-stale-tasks.sh" || stale_exit=$?
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --log-file "${LOG_FILE}" || filing_exit=$?
    "${SCRIPT_DIR}/update-heartbeat.sh" || heartbeat_exit=$?
else
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --dry-run --log-file "${LOG_FILE}" || filing_exit=$?
fi

if [ "${stale_exit}" -ne 0 ] || [ "${filing_exit}" -ne 0 ] || [ "${heartbeat_exit}" -ne 0 ]; then
    exit 1
fi
