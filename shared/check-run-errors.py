#!/usr/bin/env python3
"""Scan an agent run-log for error signals.

Reads the file at argv[1] (typically /tmp/prompt-output.txt) and checks for
errors using two strategies:

1. JSON code blocks: parse any ```json ... ``` block in the file as a run-log
   document and check for a non-empty 'errors' array or status=='failure'.
   This handles the real agent output format where the run log is emitted as
   a markdown-fenced JSON block.

2. JSON lines (fallback): check every single-line JSON object, since the file
   may concatenate several run logs (one per stage). Handles compact JSON
   output (e.g. the test-fixture format where the claude result field is a
   single-line JSON string).

With --transcript <path>: reads the Claude Code JSONL transcript instead, collects
all assistant text entries, and runs the same has_errors() check on the combined text.

With --worker-failure <path>: reads a worker report and prints a JSON object with
the classified step and kind for the first detected failure.

Exits 1 if errors are detected, 0 otherwise. Exits 0 on any read/parse error
so a missing or malformed log never falsely fails a build.
"""

import argparse
import json
import re
import sys

# Step names from the worker system-prompt that are valid for worker_<step> classification.
_PROMPT_STEP_NAMES = frozenset({
    'read_stage_config', 'read_spec', 'implement', 'tests', 'commit',
    'commit_partial', 'gh_comment', 'claim_release',
})


def iter_run_logs(content):
    """Yield each parsed run-log dict found in content.

    Checks markdown JSON code blocks first, then single-line JSON objects.
    """
    # Primary: JSON from markdown code blocks
    for match in re.finditer(r'```(?:json)?\s*\n(.*?)```', content, re.DOTALL):
        try:
            d = json.loads(match.group(1))
            if isinstance(d, dict):
                yield d
        except (json.JSONDecodeError, ValueError):
            continue

    # Fallback: single-line JSON objects (compact result format). The file may
    # hold several run logs (minordomo-steps concatenates one per stage).
    for line in content.splitlines():
        line = line.strip()
        if not line.startswith('{'):
            continue
        try:
            d = json.loads(line)
            if isinstance(d, dict):
                yield d
        except (json.JSONDecodeError, ValueError):
            continue


def has_errors(content):
    for d in iter_run_logs(content):
        if d.get('status') == 'failure' or d.get('errors'):
            return True
    return False


def classify_worker_failure(content):
    """Classify the first worker failure found in content.

    Returns a dict with 'step' and 'kind':
    - step: 'worker_<step>' using the first failed step name if it is a known
      prompt step name, otherwise 'worker_unknown'
    - kind: 'needs_input' if the log signals a needs-input situation,
      otherwise 'worker_failed'
    """
    for d in iter_run_logs(content):
        if not (d.get('status') == 'failure' or d.get('errors')):
            continue
        # Detect needs_input at top level or in any error entry
        is_needs_input = d.get('kind') == 'needs_input' or any(
            isinstance(e, dict) and e.get('kind') == 'needs_input'
            for e in d.get('errors', [])
        )
        kind = 'needs_input' if is_needs_input else 'worker_failed'
        # Find the first failed step name from the steps array
        step = 'worker_unknown'
        for s in d.get('steps', []):
            if isinstance(s, dict) and s.get('status') == 'error':
                name = s.get('step', '')
                if name in _PROMPT_STEP_NAMES:
                    step = f'worker_{name}'
                break
        return {'step': step, 'kind': kind}
    return {'step': 'worker_unknown', 'kind': 'worker_failed'}


def read_transcript_text(path):
    """Collect all assistant text content from a Claude Code JSONL transcript."""
    parts = []
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    entry = json.loads(line)
                except json.JSONDecodeError:
                    continue
                if entry.get('type') != 'assistant':
                    continue
                msg = entry.get('message', {})
                content = msg.get('content', [])
                if isinstance(content, list):
                    text = ''.join(
                        c.get('text', '') for c in content
                        if isinstance(c, dict) and c.get('type') == 'text'
                    )
                    if text:
                        parts.append(text)
                elif isinstance(content, str) and content:
                    parts.append(content)
    except Exception:
        return ''
    return '\n'.join(parts)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file', nargs='?', help='path to run log file')
    parser.add_argument('--transcript', metavar='PATH', help='Claude Code JSONL transcript file')
    parser.add_argument('--worker-failure', metavar='PATH',
                        help='classify the worker failure in a report file and print JSON')
    args = parser.parse_args()

    if args.worker_failure:
        try:
            content = open(args.worker_failure).read()
        except Exception:
            content = ''
        print(json.dumps(classify_worker_failure(content)))
        sys.exit(0)

    if args.transcript:
        content = read_transcript_text(args.transcript)
        sys.exit(1 if has_errors(content) else 0)

    if not args.file:
        print("Usage: check-run-errors.py <path-to-run-log>", file=sys.stderr)
        sys.exit(0)

    try:
        content = open(args.file).read()
        sys.exit(1 if has_errors(content) else 0)
    except Exception:
        sys.exit(0)


if __name__ == "__main__":
    main()
