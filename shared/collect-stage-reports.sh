#!/usr/bin/env bash
# Collect all stage reports into a single output file.
# Usage: collect-stage-reports.sh <output_file>
#
# Joins /tmp/job-error.txt (if present) and /tmp/prompt-output-stage<N>.txt files
# (sorted numerically by stage number) into <output_file>. Runs notify-pr-discord.js
# on each stage report. Missing files are fine; failed notifications don't fail the script.
# Override the report directory with STAGE_REPORTS_DIR (default: /tmp).

set -euo pipefail

OUTPUT="${1:?Usage: collect-stage-reports.sh <output_file>}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORTS_DIR="${STAGE_REPORTS_DIR:-/tmp}"

: > "$OUTPUT"

# Job-level error (setup failure, no-stages) comes first, without a Discord notification.
JOB_ERROR="$REPORTS_DIR/job-error.txt"
if [[ -f "$JOB_ERROR" ]]; then
    cat "$JOB_ERROR" >> "$OUTPUT"
    printf '\n' >> "$OUTPUT"
fi

# Stage reports in numeric order, each followed by a Discord notification.
shopt -s nullglob
stage_files=("$REPORTS_DIR"/prompt-output-stage*.txt)
shopt -u nullglob

if [[ ${#stage_files[@]} -gt 0 ]]; then
    while IFS= read -r f; do
        cat "$f" >> "$OUTPUT"
        printf '\n' >> "$OUTPUT"
        node "$SCRIPT_DIR/notify-pr-discord.js" "$f" 2>/dev/null || true
    done < <(printf '%s\n' "${stage_files[@]}" | sort -V)
fi
