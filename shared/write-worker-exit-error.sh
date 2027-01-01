#!/usr/bin/env bash
# Append a structured run-log error to the stage report when claude exits non-zero.
# Usage: write-worker-exit-error.sh <stage_report_file> <exit_code> [<claude_output_file>]
#
# If <claude_output_file> is provided and is valid JSON with a non-empty 'result' field,
# its text is included in the message. For exit code 137, says the process was killed.
# Reads EPIC_KEY and STAGE_NUM from the environment.

set -euo pipefail

REPORT="${1:?Usage: write-worker-exit-error.sh <stage_report_file> <exit_code> [<claude_output_file>]}"
EXIT_CODE="${2:?Usage: write-worker-exit-error.sh <stage_report_file> <exit_code> [<claude_output_file>]}"
CLAUDE_OUTPUT="${3:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

python3 -c "
import json, os, sys
sys.path.insert(0, sys.argv[1])
from failure_report import safe_message

exit_code    = sys.argv[2]
output_file  = sys.argv[3]
epic_key     = os.environ.get('EPIC_KEY', '')
stage_num    = os.environ.get('STAGE_NUM', '')

# Determine message
result_text = ''
if output_file:
    try:
        with open(output_file) as f:
            content = f.read().strip()
        if content:
            data = json.loads(content)
            result_text = str(data.get('result', '') or '')
    except Exception:
        pass

if exit_code == '137':
    raw = 'claude process was killed (exit 137), likely out of memory'
elif result_text:
    raw = 'claude exited ' + exit_code + ': ' + result_text
else:
    raw = 'claude exited ' + exit_code + ' without a run log'

message = safe_message(raw)

err = {'step': 'run_worker', 'kind': 'claude_exit_nonzero', 'message': message,
       'next': os.environ.get('WORKER_EXIT_NEXT', 'the sweep releases the claim after 12 hours')}
log = {'epic_key': epic_key, 'stage_num': stage_num, 'status': 'failure',
       'steps': [{'step': 'run_worker', 'status': 'error', 'message': message}],
       'errors': [err]}
print(json.dumps(log))
" "$SCRIPT_DIR" "$EXIT_CODE" "$CLAUDE_OUTPUT" >> "$REPORT"
