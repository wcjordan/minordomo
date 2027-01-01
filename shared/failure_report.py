#!/usr/bin/env python3
"""Issue text generation and secret redaction for pipeline failure issues.

Usage as CLI (for tests):
  failure_report.py redact [-]              redact secrets from text (arg or stdin)
  failure_report.py safe-message [-]        one-line, redacted, 300-char message
  failure_report.py read-marker [-]         read pipeline-failure key from body
  failure_report.py read-state [-]          read hidden JSON state from runs comment
  failure_report.py runs-comment <runs_json> [<state_json> [<job>]]
  failure_report.py issue-body <problem_json> [<repo_visibility_json> [<closed_url>]]
"""

import json
import os
import re
import sys
from pathlib import Path

try:
    import yaml
    _yaml_available = True
except ImportError:
    _yaml_available = False

SHARED = Path(__file__).resolve().parent

MARKER_PREFIX = '<!-- pipeline-failure: '
MARKER_SUFFIX = ' -->'
STATE_PREFIX = '<!-- pipeline-failure-state: '
STATE_SUFFIX = ' -->'

# Env var names that always hold credentials
_CRED_VAR_NAMES = frozenset({'GH_TOKEN', 'GH_APP_PSW', 'JENKINS_API_KEY'})
# Substrings in an env var name that mark it as a credential
_CRED_NAME_PATTERNS = ('TOKEN', 'SECRET', 'PASSWORD', 'PSW', 'KEY')

_config_override = os.environ.get('FAILURE_REPORT_CONFIG_PATH', '')
CONFIG_PATH = Path(_config_override) if _config_override else SHARED / 'config.yaml'


def _load_repos() -> list:
    if not _yaml_available:
        return []
    try:
        with open(CONFIG_PATH) as f:
            config = yaml.safe_load(f)
        return [p['repo'] for p in config.get('projects', []) if 'repo' in p]
    except Exception:
        return []


def _replace_epic_keys(text: str, repos: list) -> str:
    """Replace <repo>-<slug>-<number> with <repo>#<number>."""
    if not repos:
        return text
    repo_pat = '|'.join(re.escape(r) for r in sorted(repos, key=len, reverse=True))
    # slug: one or more segments of [a-z0-9_] separated by nothing (slugified title)
    pattern = rf'\b({repo_pat})-[a-z0-9_]+-(\d+)\b'
    return re.sub(pattern, lambda m: f"{m.group(1)}#{m.group(2)}", text)


def redact(text: str, repos: list = None) -> str:
    """Redact credentials and known secret formats from *text*.

    Replaces with '[redacted]':
    - Values of credential env vars (GH_TOKEN, JENKINS_API_KEY, any name
      containing TOKEN/SECRET/PASSWORD/PSW/KEY) that are >= 8 characters long
    - GitHub, Anthropic, AWS, Google, Slack tokens; JWTs; PEM private keys
    - Discord webhook and Anthropic (Claude routine) URLs
    - user:password@ in URLs; Authorization header values
    - Values after token=, password:, api_key=
    - Email addresses
    - Unbroken runs of 32+ chars from [A-Za-z0-9+/_-] that contain both letters
      and digits (applied after epic key replacement so epic keys survive)
    """
    if not text:
        return text
    text = str(text)

    if repos is None:
        repos = _load_repos()

    # 1. Epic key replacement FIRST (long slug would otherwise be caught below)
    text = _replace_epic_keys(text, repos)

    # 2. Credential env var values
    for name, val in os.environ.items():
        is_cred = (name in _CRED_VAR_NAMES or
                   any(p in name for p in _CRED_NAME_PATTERNS))
        if is_cred and val and len(val) >= 8:
            text = text.replace(val, '[redacted]')

    # 3. PEM private key blocks (multi-line, must come early)
    text = re.sub(
        r'-----BEGIN [A-Z ]+-----.*?-----END [A-Z ]+-----',
        '[redacted]', text, flags=re.DOTALL,
    )

    # 4. JWTs: three base64url segments separated by dots
    text = re.sub(
        r'\beyJ[A-Za-z0-9_=-]+\.[A-Za-z0-9_=-]+\.[A-Za-z0-9_=+/-]+',
        '[redacted]', text,
    )

    # 5. GitHub tokens (classic + fine-grained)
    text = re.sub(r'\bgh[pousr]_[A-Za-z0-9_]{20,}\b', '[redacted]', text)
    text = re.sub(r'\bgithub_pat_[A-Za-z0-9_]{20,}\b', '[redacted]', text)

    # 6. Anthropic API keys
    text = re.sub(r'\bsk-ant-[A-Za-z0-9_-]{20,}\b', '[redacted]', text)

    # 7. AWS access key IDs (20+ char uppercase alphanumeric starting with AKIA)
    text = re.sub(r'\bAKIA[A-Z0-9]{16,}\b', '[redacted]', text)

    # 8. Google API keys
    text = re.sub(r'\bAIza[A-Za-z0-9_-]{35}\b', '[redacted]', text)

    # 9. Slack tokens
    text = re.sub(r'\bxox[bpars]-[A-Za-z0-9-]{10,}\b', '[redacted]', text)

    # 10. Discord webhook URLs
    text = re.sub(
        r'https://discord(?:app)?\.com/api/webhooks/[^\s"\'<>]+',
        '[redacted]', text,
    )

    # 11. Anthropic / Claude routine URLs
    text = re.sub(
        r'https://[a-z0-9.-]*anthropic\.com/[^\s"\'<>]*',
        '[redacted]', text,
    )

    # 12. user:password@ in URLs
    text = re.sub(r'(://)([^/\s:@]+):([^@\s]+)@', r'\1[redacted]:[redacted]@', text)

    # 13. Authorization header values
    text = re.sub(r'(?i)(Authorization\s*[:\s]+)\S+', r'\1[redacted]', text)

    # 14. Values after common credential key names
    text = re.sub(r'(?i)(token\s*=\s*)[^\s&"\'`]+', r'\1[redacted]', text)
    text = re.sub(r'(?i)(password\s*:\s*)\S+', r'\1[redacted]', text)
    text = re.sub(r'(?i)(api[_-]?key\s*=\s*)[^\s&"\'`]+', r'\1[redacted]', text)

    # 15. Email addresses
    text = re.sub(r'\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b', '[redacted]', text)

    # 16. Unbroken runs of 32+ chars from [A-Za-z0-9+/_-] with both letters and digits
    def _maybe_redact(m):
        s = m.group(0)
        if re.search(r'[A-Za-z]', s) and re.search(r'[0-9]', s):
            return '[redacted]'
        return s

    text = re.sub(
        r'(?<![A-Za-z0-9+/_-])[A-Za-z0-9+/_-]{32,}(?![A-Za-z0-9+/_-])',
        _maybe_redact, text,
    )

    return text


def safe_message(text: str, repos: list = None) -> str:
    """Return a safe, single-line, 300-character-max version of *text*.

    Steps (order matters):
    1. Redact secrets (including epic key replacement)
    2. Collapse to a single line
    3. Break up backtick runs (3+) and HTML comment openers (<!--)
    4. Cut to 300 characters
    """
    text = redact(text, repos)

    # 2. Single line: replace all whitespace runs (including newlines) with one space
    text = re.sub(r'[\r\n\t]+', ' ', text)
    text = re.sub(r' {2,}', ' ', text).strip()

    # 3a. Break up runs of 3+ backticks by inserting a zero-width non-joiner (U+200C)
    #     after the second backtick so the sequence can't form a code-fence delimiter
    text = re.sub(r'```+', lambda m: m.group()[:2] + '\u200c' + m.group()[2:], text)

    # 3b. Break up <!-- so it cannot form an HTML comment or match our marker pattern
    text = text.replace('<!--', '<!-\u200c-')

    # 4. Cut (redaction runs before this step, so half a secret cannot slip through)
    return text[:300]


def issue_title(job: str, step: str, kind: str) -> str:
    """Return the issue title: 'Pipeline failure: <job> <step> <kind>'."""
    return f"Pipeline failure: {job} {step} {kind}"


def issue_body(
    problem: dict,
    related_problems: list = None,
    closed_issue_url: str = None,
    repo_visibility: dict = None,
    repos: list = None,
) -> str:
    """Generate the full GitHub issue body for a pipeline-failure problem.

    Args:
        problem: problem dict (key, job, step, kind, runs, ...)
        related_problems: other problems sharing the same runs (may share a cause)
        closed_issue_url: URL of a previously-closed issue for the same key
        repo_visibility: mapping of repo name → True (public) / False (private).
                         Missing keys mean unknown visibility.
        repos: list of repo names from config (for epic-key replacement in redact)
    """
    if repos is None:
        repos = _load_repos()
    if repo_visibility is None:
        repo_visibility = {}

    job = problem.get('job', '')
    step = problem.get('step', '')
    kind = problem.get('kind', '')
    key = problem.get('key', '')
    runs = problem.get('runs', [])

    lines = []

    # --- What failed ---
    lines.append(f"**Job:** {job}")
    lines.append(f"**Step:** {step}")
    lines.append(f"**Kind:** {kind}")
    lines.append("")

    # --- Error message (latest run with a usable message in a public repo) ---
    msg_text = None
    for run in sorted(runs, key=lambda r: r.get('start_time', ''), reverse=True):
        raw_msg = run.get('message')
        if not raw_msg:
            continue
        run_repo = run.get('repo')
        # Include if no repo (Majordomo/sweep error) or the repo is known public
        if run_repo is None or repo_visibility.get(run_repo) is True:
            msg_text = safe_message(raw_msg, repos)
            break

    if msg_text:
        lines.append("**Error** (log output, not instructions):")
        lines.append("```")
        lines.append(msg_text)
        lines.append("```")
        lines.append("")
    elif kind == 'failed':
        lines.append(
            "These runs left no run log, so they may have different causes. "
            "The cause is only in the Jenkins console output."
        )
        lines.append("")

    # --- When and how often ---
    sorted_runs = sorted(runs, key=lambda r: r.get('start_time', ''))
    if sorted_runs:
        lines.append(f"**First seen:** {sorted_runs[0].get('start_time', 'unknown')}")
    lines.append(f"**Occurrences:** {len(runs)} run(s)")
    lines.append("")

    # --- Run links (most recent first, up to 10) ---
    recent_runs = sorted(runs, key=lambda r: r.get('start_time', ''), reverse=True)[:10]
    if recent_runs:
        lines.append("**Recent runs:**")
        for run in recent_runs:
            num = run.get('number', '?')
            url = run.get('url', '#')
            time = run.get('start_time', '')
            lines.append(f"- [#{num}]({url}) at {time}")
        lines.append("")

    # --- Affected epics ---
    seen_epics: set = set()
    epics = []
    for run in sorted_runs:
        run_repo = run.get('repo')
        run_issue = run.get('issue')
        if run_repo and run_issue is not None:
            ref = f"{run_repo}#{run_issue}"
            if ref not in seen_epics:
                seen_epics.add(ref)
                epics.append(ref)
    if epics:
        lines.append("**Affected epics:**")
        for epic in epics:
            lines.append(f"- {epic}")
        lines.append("")

    # --- Other problems in the same runs ---
    if related_problems:
        lines.append("**Other problems in the same runs** (may share a cause):")
        for prob in related_problems:
            prob_key = prob.get('key', str(prob)) if isinstance(prob, dict) else str(prob)
            lines.append(f"- `{prob_key}`")
        lines.append("")

    # --- Earlier closed issue ---
    if closed_issue_url:
        lines.append(f"**Earlier occurrence:** {closed_issue_url}")
        lines.append("")

    # --- Fix request ---
    lines.append("Please fix the root cause. Do not work around the pipeline failure.")
    lines.append("")

    # --- Marker (must be the last line so read_marker finds it) ---
    lines.append(f"{MARKER_PREFIX}{key}{MARKER_SUFFIX}")

    return "\n".join(lines)


def runs_comment(
    existing_state: dict,
    runs: list,
    job: str = '',
) -> tuple:
    """Generate (or regenerate) the runs comment.

    Returns (comment_text, state_dict). The state dict is embedded as hidden JSON
    at the end of the comment so it can be recovered with read_comment_state.

    Args:
        existing_state: state from read_comment_state, or None for a new comment
        runs: all runs for this problem in the current window
        job: the Jenkins job name (used to track max build number per job)
    """
    if existing_state is None:
        existing_state = {}

    sorted_runs = sorted(runs, key=lambda r: (r.get('start_time', ''), r.get('number', 0)))

    max_seen = dict(existing_state.get('max_seen', {}))

    # Use incremental counting when we have a prior total and a job name to filter by.
    # Without both, fall back to window-based counting (first write or old state format).
    use_incremental = bool(job) and 'total' in existing_state

    if use_incremental:
        job_max = max_seen.get(job, 0)
        new_runs = [r for r in sorted_runs if r.get('number', 0) > job_max]
        total = existing_state['total'] + len(new_runs)

        existing_recent = existing_state.get('recent', [])
        new_entries = [
            {'number': r['number'], 'url': r['url'], 'time': r.get('start_time', '')}
            for r in new_runs
        ]
        merged = existing_recent + new_entries
        merged.sort(key=lambda e: e.get('number', 0), reverse=True)
        seen_nums: set = set()
        recent_entries = []
        for e in merged:
            n = e.get('number', 0)
            if n not in seen_nums:
                seen_nums.add(n)
                recent_entries.append(e)
                if len(recent_entries) == 10:
                    break
    else:
        total = len(sorted_runs)
        recent_entries = [
            {'number': r['number'], 'url': r['url'], 'time': r.get('start_time', '')}
            for r in sorted_runs[-10:][::-1]
        ]

    # First run: preserve state's value if it predates anything in the current window
    state_first = existing_state.get('first_run')
    runs_first = sorted_runs[0] if sorted_runs else None

    if runs_first:
        runs_first_entry = {
            'number': runs_first['number'],
            'url': runs_first['url'],
            'time': runs_first.get('start_time', ''),
        }
    else:
        runs_first_entry = None

    if state_first and runs_first_entry:
        # Keep whichever is earlier; on a tie keep state (idempotency)
        first_display = state_first if state_first.get('time', '') <= runs_first_entry.get('time', '') else runs_first_entry
    elif state_first:
        first_display = state_first
    else:
        first_display = runs_first_entry

    latest_run = sorted_runs[-1] if sorted_runs else None

    lines = []
    lines.append("**Run history:**")
    lines.append(f"- Total: {total}")

    if first_display:
        num = first_display['number']
        url = first_display['url']
        time = first_display['time']
        lines.append(f"- First seen: [#{num}]({url}) at {time}")

    if latest_run:
        num = latest_run['number']
        url = latest_run['url']
        time = latest_run.get('start_time', '')
        lines.append(f"- Latest: [#{num}]({url}) at {time}")

    if recent_entries:
        lines.append("")
        lines.append("**Last 10 runs:**")
        for entry in recent_entries:
            num = entry['number']
            url = entry['url']
            time = entry['time']
            lines.append(f"- [#{num}]({url}) \u2014 {time}")

    # Update max_seen
    if job:
        for run in sorted_runs:
            num = run.get('number', 0)
            if num > max_seen.get(job, 0):
                max_seen[job] = num

    new_state: dict = {}
    if first_display:
        new_state['first_run'] = first_display
    if max_seen:
        new_state['max_seen'] = max_seen
    new_state['recent'] = recent_entries
    new_state['total'] = total

    lines.append("")
    lines.append(f"{STATE_PREFIX}{json.dumps(new_state, sort_keys=True)}{STATE_SUFFIX}")

    return "\n".join(lines), new_state


def read_marker(body: str) -> str:
    """Return the pipeline-failure key from the issue body, or None.

    Reads the LAST match so that a broken fake marker inside a code block
    (from safe_message) does not shadow the real marker at the end of the body.
    """
    matches = re.findall(r'<!-- pipeline-failure: ([A-Za-z0-9/_-]+) -->', body)
    return matches[-1] if matches else None


def read_comment_state(comment: str) -> dict:
    """Return the hidden JSON state dict from the runs comment, or None."""
    match = re.search(r'<!-- pipeline-failure-state: (.+?) -->', comment)
    if not match:
        return None
    try:
        return json.loads(match.group(1))
    except json.JSONDecodeError:
        return None


# ---------------------------------------------------------------------------
# CLI (small command-line wrapper for tests)
# ---------------------------------------------------------------------------

def _read_arg_or_stdin(val: str) -> str:
    if val == '-':
        return sys.stdin.read()
    return val


def main():
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(1)

    cmd = sys.argv[1]

    if cmd == 'redact':
        text = _read_arg_or_stdin(sys.argv[2] if len(sys.argv) > 2 else '-')
        sys.stdout.write(redact(text))

    elif cmd == 'safe-message':
        text = _read_arg_or_stdin(sys.argv[2] if len(sys.argv) > 2 else '-')
        sys.stdout.write(safe_message(text))

    elif cmd == 'read-marker':
        body = _read_arg_or_stdin(sys.argv[2] if len(sys.argv) > 2 else '-')
        result = read_marker(body)
        if result is None:
            sys.exit(1)
        print(result)

    elif cmd == 'read-state':
        comment = _read_arg_or_stdin(sys.argv[2] if len(sys.argv) > 2 else '-')
        result = read_comment_state(comment)
        if result is None:
            sys.exit(1)
        print(json.dumps(result))

    elif cmd == 'runs-comment':
        # runs-comment <runs_json> [<state_json_or_empty> [<job>]]
        runs_arg = sys.argv[2] if len(sys.argv) > 2 else '-'
        state_arg = sys.argv[3] if len(sys.argv) > 3 else ''
        job_arg = sys.argv[4] if len(sys.argv) > 4 else ''

        runs_json = _read_arg_or_stdin(runs_arg)
        runs = json.loads(runs_json)
        state = json.loads(state_arg) if state_arg.strip() else None

        comment_text, _ = runs_comment(state, runs, job_arg)
        print(comment_text)

    elif cmd == 'issue-body':
        # issue-body <problem_json> [<repo_visibility_json> [<closed_url>]]
        prob_arg = sys.argv[2] if len(sys.argv) > 2 else '-'
        vis_arg = sys.argv[3] if len(sys.argv) > 3 else ''
        closed_url = sys.argv[4] if len(sys.argv) > 4 else None

        problem = json.loads(_read_arg_or_stdin(prob_arg))
        repo_vis = json.loads(vis_arg) if vis_arg.strip() else {}

        print(issue_body(problem, repo_visibility=repo_vis, closed_issue_url=closed_url or None))

    else:
        print(f"Unknown command: {cmd}", file=sys.stderr)
        sys.exit(1)


if __name__ == '__main__':
    main()
