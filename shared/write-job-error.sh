#!/usr/bin/env bash
# Append a structured run-log error to a report file.
# Usage: write-job-error.sh <report_file> <step> <kind> <message_file>
#
# The message is the last 10 non-empty lines of <message_file>, passed through
# safe_message to redact secrets and cap length. Uses a generic message if the
# file is missing or empty.
# Writes a one-line JSON run log with one structured error.

set -euo pipefail

REPORT="${1:?Usage: write-job-error.sh <report_file> <step> <kind> <message_file>}"
STEP="${2:?Usage: write-job-error.sh <report_file> <step> <kind> <message_file>}"
KIND="${3:?Usage: write-job-error.sh <report_file> <step> <kind> <message_file>}"
MSG_FILE="${4:?Usage: write-job-error.sh <report_file> <step> <kind> <message_file>}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Read last 10 non-empty lines from the message file
if [[ -f "$MSG_FILE" ]] && [[ -s "$MSG_FILE" ]]; then
    raw_msg=$(grep -v '^[[:space:]]*$' "$MSG_FILE" | tail -10 || true)
else
    raw_msg=""
fi

# Pass message via stdin to avoid shell-quoting issues with special characters.
printf '%s' "$raw_msg" | python3 -c "
import json, sys
sys.path.insert(0, sys.argv[1])
from failure_report import safe_message

raw  = sys.stdin.read()
step = sys.argv[2]
kind = sys.argv[3]

message = safe_message(raw) if raw.strip() else step + ' failed'

err = {'step': step, 'kind': kind, 'message': message, 'next': 'check the build log', 'retried': False}
log = {'status': 'failure', 'errors': [err]}
print(json.dumps(log))
" "$SCRIPT_DIR" "$STEP" "$KIND" >> "$REPORT"
