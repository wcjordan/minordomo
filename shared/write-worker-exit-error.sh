#!/usr/bin/env bash
# Append a structured run-log error to the stage report when claude exits non-zero.
# Usage: write-worker-exit-error.sh <stage_report_file> <exit_code>
# Reads EPIC_KEY and STAGE_NUM from the environment.

set -euo pipefail

REPORT="${1:?Usage: write-worker-exit-error.sh <stage_report_file> <exit_code>}"
EXIT_CODE="${2:?Usage: write-worker-exit-error.sh <stage_report_file> <exit_code>}"

python3 -c "
import json, os, sys
exit_code = sys.argv[1]
epic_key  = os.environ.get('EPIC_KEY', '')
stage_num = os.environ.get('STAGE_NUM', '')
message   = 'claude exited ' + exit_code + ' without a run log'
err = {'step': 'run_worker', 'kind': 'claude_exit_nonzero', 'message': message,
       'next': 'retried on the next run'}
log = {'epic_key': epic_key, 'stage_num': stage_num, 'status': 'failure',
       'steps': [{'step': 'run_worker', 'status': 'error', 'message': message}],
       'errors': [err]}
print(json.dumps(log))
" "$EXIT_CODE" >> "$REPORT"
