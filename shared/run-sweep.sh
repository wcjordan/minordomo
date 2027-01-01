#!/usr/bin/env bash
# Runs the full sweep: releases stale claims, files pipeline-failure issues, updates heartbeat.
# On branches other than BASE_BRANCH, skips stale-claim release, uses --dry-run for filing,
# and skips the heartbeat update.
# Exits non-zero if any step failed.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${SWEEP_LOG_FILE:-/tmp/sweep-run.log}"

rm -f "${LOG_FILE}"

stale_exit=0
filing_exit=0
heartbeat_exit=0

stale_err="${LOG_FILE}.stale.err"
heartbeat_err="${LOG_FILE}.heartbeat.err"
filer_err="${LOG_FILE}.filer.err"

if [ "${BRANCH_NAME:-}" = "${BASE_BRANCH:-main}" ]; then
    "${SCRIPT_DIR}/sweep-stale-tasks.sh" 2> "${stale_err}" || stale_exit=$?
    cat "${stale_err}" >&2
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --log-file "${LOG_FILE}" 2> "${filer_err}" || filing_exit=$?
    cat "${filer_err}" >&2
    "${SCRIPT_DIR}/update-heartbeat.sh" 2> "${heartbeat_err}" || heartbeat_exit=$?
    cat "${heartbeat_err}" >&2
else
    python3 "${SCRIPT_DIR}/file-failure-issues.py" --dry-run --log-file "${LOG_FILE}" 2> "${filer_err}" || filing_exit=$?
    cat "${filer_err}" >&2
fi

# Append structured error entries after the filer has run (and potentially written its own log).
# If the filer failed without writing a log, append a file_issues error first.
if [ "${filing_exit}" -ne 0 ] && [ ! -s "${LOG_FILE}" ]; then
    "${SCRIPT_DIR}/write-job-error.sh" "${LOG_FILE}" "file_issues" "script_failed" "${filer_err}"
fi
if [ "${stale_exit}" -ne 0 ]; then
    "${SCRIPT_DIR}/write-job-error.sh" "${LOG_FILE}" "stale_sweep" "script_failed" "${stale_err}"
fi
if [ "${heartbeat_exit}" -ne 0 ]; then
    "${SCRIPT_DIR}/write-job-error.sh" "${LOG_FILE}" "heartbeat" "script_failed" "${heartbeat_err}"
fi

if [ "${stale_exit}" -ne 0 ] || [ "${filing_exit}" -ne 0 ] || [ "${heartbeat_exit}" -ne 0 ]; then
    exit 1
fi
