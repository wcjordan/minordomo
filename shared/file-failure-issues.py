#!/usr/bin/env python3
"""File and update GitHub issues for recurring pipeline failures.

Usage: file-failure-issues.py [--dry-run] [--log-file <path>]

Reads recent pipeline failures from Jenkins via failed-runs.py, applies
the filing rules, and creates or updates GitHub issues with the labels
backlog and pipeline-failure in the minordomo repository.

Run log steps: read_jenkins, check_majordomo, file_issues.
Exits 1 if any step has errors.
"""

import argparse
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

import yaml

SHARED = Path(__file__).resolve().parent
OWNER = "wcjordan"
TARGET_REPO = "minordomo"
MAJORDOMO_STALE_HOURS = 3
PIPELINE_FAILURE_BOT = "jenkins-flipperkid[bot]"


def _make_error(step, kind, message, next_action):
    return {"step": step, "kind": kind, "message": message, "next": next_action}

_config_override = os.environ.get('FILE_FAILURE_ISSUES_CONFIG_PATH', '')
CONFIG_PATH = Path(_config_override) if _config_override else SHARED / 'config.yaml'


def _load_failure_report():
    spec = importlib.util.spec_from_file_location(
        'failure_report', SHARED / 'failure_report.py'
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _find_script(name: str) -> str:
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def _gh_get(path):
    """Call gh api GET with pagination and return parsed JSON."""
    result = subprocess.run(
        ['gh', 'api', '--paginate', path],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"gh api GET {path} exited {result.returncode}: {result.stderr.strip()[:200]}"
        )
    return json.loads(result.stdout)


def _gh_post(path, data):
    """Call gh api POST with JSON body and return parsed response."""
    with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
        json.dump(data, f)
        tmpfile = f.name
    try:
        result = subprocess.run(
            ['gh', 'api', '--method', 'POST', '--input', tmpfile, path],
            capture_output=True, text=True
        )
        if result.returncode != 0:
            raise RuntimeError(
                f"gh api POST {path} exited {result.returncode}: {result.stderr.strip()[:200]}"
            )
        return json.loads(result.stdout) if result.stdout.strip() else {}
    finally:
        os.unlink(tmpfile)


def _gh_patch(path, data):
    """Call gh api PATCH with JSON body and return parsed response."""
    with tempfile.NamedTemporaryFile(mode='w', suffix='.json', delete=False) as f:
        json.dump(data, f)
        tmpfile = f.name
    try:
        result = subprocess.run(
            ['gh', 'api', '--method', 'PATCH', '--input', tmpfile, path],
            capture_output=True, text=True
        )
        if result.returncode != 0:
            raise RuntimeError(
                f"gh api PATCH {path} exited {result.returncode}: {result.stderr.strip()[:200]}"
            )
        return json.loads(result.stdout) if result.stdout.strip() else {}
    finally:
        os.unlink(tmpfile)


def _get_repo_visibility(repo, cache):
    """Return True if public, False if private, None if unknown. Caches per run."""
    if repo in cache:
        return cache[repo]
    try:
        data = _gh_get(f"/repos/{OWNER}/{repo}")
        visibility = not data.get('private', True)
        cache[repo] = visibility
    except Exception:
        cache[repo] = None
    return cache[repo]


def _meets_threshold(runs, problem, min_runs):
    """Return True if runs meet the filing threshold."""
    if problem.get('retried') is False:
        return True
    # Check if any run has retried: false
    for run in runs:
        pass  # runs don't carry retried; it's on the problem
    return len(runs) >= min_runs


def _get_issue_comments(repo, number):
    """Return list of comments for an issue."""
    return _gh_get(f"/repos/{OWNER}/{repo}/issues/{number}/comments")


def _find_runs_comment(comments):
    """Return the first comment with hidden pipeline-failure-state JSON, or None."""
    fr = _load_failure_report()
    for comment in comments:
        body = comment.get('body', '')
        state = fr.read_comment_state(body)
        if state is not None:
            return comment
    return None


def _new_runs_are_needed(existing_comment, problem_runs, job, fr):
    """Return True if there are new runs not yet counted in the existing comment."""
    if not existing_comment:
        return bool(problem_runs)
    state = fr.read_comment_state(existing_comment.get('body', ''))
    if not state:
        return bool(problem_runs)
    max_seen = state.get('max_seen', {})
    max_job = max_seen.get(job, 0)
    for run in problem_runs:
        if run.get('number', 0) > max_job:
            return True
    return False


def _update_open_issue(issue, problem, fr, job, dry_run, file_errors):
    """Update the runs comment on an existing open issue."""
    number = issue['number']
    runs = problem.get('runs', [])
    try:
        comments = _get_issue_comments(TARGET_REPO, number)
        runs_comment = _find_runs_comment(comments)
        existing_state = fr.read_comment_state(runs_comment['body']) if runs_comment else None

        if not _new_runs_are_needed(runs_comment, runs, job, fr):
            return  # idempotent: nothing to do

        comment_text, _ = fr.runs_comment(existing_state, runs, job)

        if dry_run:
            print(f"[dry-run] would update runs comment on issue #{number}")
            return

        if runs_comment:
            comment_id = runs_comment['id']
            _gh_patch(
                f"/repos/{OWNER}/{TARGET_REPO}/issues/comments/{comment_id}",
                {'body': comment_text}
            )
        else:
            _gh_post(
                f"/repos/{OWNER}/{TARGET_REPO}/issues/{number}/comments",
                {'body': comment_text}
            )
    except Exception as e:
        file_errors.append(f"failed to update runs comment on issue #{number}: {e}")


def _file_new_issue(problem, fr, repo_visibility_cache, repos, dry_run, file_errors,
                    closed_url=None):
    """Create a new pipeline-failure issue. Returns (issue_number, url) or None on error."""
    key = problem['key']
    job = problem.get('job', '')
    step = problem.get('step', '')
    kind = problem.get('kind', '')
    runs = problem.get('runs', [])

    # Build visibility map for affected repos
    repo_vis = {}
    for run in runs:
        run_repo = run.get('repo')
        if run_repo and run_repo not in repo_vis:
            repo_vis[run_repo] = _get_repo_visibility(run_repo, repo_visibility_cache)

    # Build related problems (other problems sharing these runs)
    # We don't have this info here, so pass empty list
    body = fr.issue_body(
        problem,
        related_problems=[],
        closed_issue_url=closed_url,
        repo_visibility=repo_vis,
        repos=repos,
    )
    title = fr.issue_title(job, step, kind)

    if dry_run:
        print(f"[dry-run] would create issue: {title}")
        return None

    try:
        response = _gh_post(
            f"/repos/{OWNER}/{TARGET_REPO}/issues",
            {'title': title, 'body': body, 'labels': ['backlog', 'pipeline-failure']}
        )
        resp_labels = {l['name'] for l in response.get('labels', [])}
        new_number = response.get('number')
        new_url = response.get('html_url') or response.get('url', '')

        if 'backlog' not in resp_labels:
            # Close the issue immediately and report the error
            try:
                _gh_patch(
                    f"/repos/{OWNER}/{TARGET_REPO}/issues/{new_number}",
                    {'state': 'closed', 'state_reason': 'not_planned'}
                )
            except Exception:
                pass
            file_errors.append(
                f"issue #{new_number} for key {key!r} was created without backlog label; closed"
            )
            return None

        # Post the runs comment
        comment_text, _ = fr.runs_comment(None, runs, job)
        _gh_post(
            f"/repos/{OWNER}/{TARGET_REPO}/issues/{new_number}/comments",
            {'body': comment_text}
        )
        return new_number, new_url

    except Exception as e:
        file_errors.append(f"failed to create issue for key {key!r}: {e}")
        return None


def _emit_log(run_id, timestamp, steps, errors, log_file=''):
    status = 'failure' if errors else 'success'
    log = {
        'run_id': run_id,
        'timestamp': timestamp,
        'status': status,
        'steps': steps,
        'errors': errors,
    }
    print(json.dumps(log))
    if log_file:
        tmp = log_file + '.tmp'
        try:
            with open(tmp, 'w') as f:
                json.dump(log, f)
                f.write('\n')
            os.replace(tmp, log_file)
        except OSError:
            pass
    return log


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dry-run', action='store_true',
                        help='Print what would be done without writing to GitHub.')
    parser.add_argument('--log-file', metavar='PATH', default='',
                        help='Write run log to this file after each step.')
    args = parser.parse_args()

    dry_run = args.dry_run or os.environ.get('MAJORDOMO_DRY_RUN') == '1'

    run_id = os.environ.get('BUILD_TAG') or datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    timestamp = datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')

    try:
        with open(CONFIG_PATH) as f:
            config = yaml.safe_load(f)
        fi_config = config.get('failure_issues', {})
        min_runs = fi_config.get('min_runs', 2)
        max_new_per_sweep = fi_config.get('max_new_per_sweep', 3)
        max_open = fi_config.get('max_open', 10)
        repos = [p['repo'] for p in config.get('projects', []) if 'repo' in p]
    except Exception as e:
        _emit_log(run_id, timestamp, [
            {'step': 'read_jenkins', 'status': 'error', 'message': f'config load failed: {e}'}
        ], [_make_error('read_jenkins', 'config_load_failed', f'config load failed: {e}',
                        'Fix config.yaml')], args.log_file)
        sys.exit(1)

    fr = _load_failure_report()
    steps = []
    errors = []

    # --- Step: read_jenkins ---
    jenkins_had_errors = False
    last_finished = {}
    problems = []

    try:
        script = _find_script('failed-runs.py')
        result = subprocess.run(['python3', script], capture_output=True, text=True)
        if not result.stdout.strip():
            raise RuntimeError(
                f"failed-runs.py produced no output (exit {result.returncode}): "
                f"{result.stderr.strip()[:200]}"
            )
        runs_data = json.loads(result.stdout)
        problems = runs_data.get('problems', [])
        last_finished = runs_data.get('last_finished', {})
        jenkins_errors = runs_data.get('errors', [])
        jenkins_warnings = runs_data.get('warnings', [])

        if jenkins_errors:
            jenkins_had_errors = True
            msg = f"{len(jenkins_errors)} Jenkins job(s) unreachable"
            step_entry = {'step': 'read_jenkins', 'status': 'error', 'message': msg}
            if jenkins_warnings:
                step_entry['warnings'] = jenkins_warnings
            steps.append(step_entry)
            for e in jenkins_errors:
                if isinstance(e, dict) and e.get('step') and e.get('kind'):
                    err = dict(e)
                    if 'next' not in err:
                        err['next'] = 'Check Jenkins connectivity'
                    errors.append(err)
                else:
                    errors.append(_make_error('read_jenkins', 'jenkins_unreachable',
                                              str(e), 'Check Jenkins connectivity'))
        else:
            step_entry = {'step': 'read_jenkins', 'status': 'ok', 'problems': len(problems)}
            if jenkins_warnings:
                step_entry['warnings'] = jenkins_warnings
            steps.append(step_entry)
    except Exception as e:
        steps.append({'step': 'read_jenkins', 'status': 'error', 'message': str(e)})
        errors.append(_make_error('read_jenkins', 'failed_runs_failed', str(e),
                                  'Check failed-runs.py logs'))
        _emit_log(run_id, timestamp, steps, errors, args.log_file)
        sys.exit(1)

    # --- Step: check_majordomo ---
    now = datetime.now(timezone.utc)
    if jenkins_had_errors:
        steps.append({'step': 'check_majordomo', 'status': 'skipped',
                      'message': 'skipped: Jenkins was unreachable'})
    else:
        maj_lf = last_finished.get('majordomo')
        if maj_lf:
            lf_dt = datetime.fromisoformat(maj_lf.replace('Z', '+00:00'))
            age_hours = (now - lf_dt).total_seconds() / 3600
            if age_hours > MAJORDOMO_STALE_HOURS:
                msg = (
                    f"last Majordomo run finished {age_hours:.1f}h ago "
                    f"(threshold: {MAJORDOMO_STALE_HOURS}h)"
                )
                steps.append({'step': 'check_majordomo', 'status': 'error',
                               'message': msg})
                errors.append(_make_error('check_majordomo', 'majordomo_stale', msg,
                                          'Check Majordomo job'))
            else:
                steps.append({'step': 'check_majordomo', 'status': 'ok'})
        else:
            msg = "no Majordomo runs found in the window"
            steps.append({'step': 'check_majordomo', 'status': 'error', 'message': msg})
            errors.append(_make_error('check_majordomo', 'majordomo_stale', msg,
                                      'Check Majordomo job'))

    # --- Step: file_issues ---
    # List all pipeline-failure issues first; bail if this fails
    try:
        all_pf_issues = _gh_get(
            f"/repos/{OWNER}/{TARGET_REPO}/issues"
            f"?labels=pipeline-failure&state=all&per_page=100"
        )
    except Exception as e:
        msg = f"could not list pipeline-failure issues: {e}"
        steps.append({'step': 'file_issues', 'status': 'error', 'message': msg})
        errors.append(_make_error('file_issues', 'list_issues_failed', msg,
                                  'Check GitHub API access'))
        _emit_log(run_id, timestamp, steps, errors, args.log_file)
        sys.exit(1)

    # Build marker→issues map and loop-guard set
    marker_to_issues = {}
    pf_issue_numbers = set()

    for issue in all_pf_issues:
        if issue.get('pull_request'):
            continue
        label_names = {l['name'] for l in issue.get('labels', [])}
        if 'pipeline-failure' not in label_names:
            continue
        pf_issue_numbers.add(issue['number'])
        user = issue.get('user', {}).get('login', '')
        if user != PIPELINE_FAILURE_BOT:
            continue
        body = issue.get('body') or ''
        key = fr.read_marker(body)
        if key:
            marker_to_issues.setdefault(key, []).append(issue)

    open_pf_count = sum(
        1 for i in all_pf_issues
        if not i.get('pull_request') and i.get('state') == 'open'
    )

    repo_visibility_cache = {}
    filed_count = 0
    held_back = []
    file_errors = []
    new_candidates = []

    for problem in problems:
        prob_key = problem['key']
        job = problem.get('job', '')
        runs = problem.get('runs', [])

        # Never file needs_input
        if problem.get('kind') == 'needs_input':
            continue

        # Loop guard: exclude runs whose epic is a pipeline-failure issue in minordomo
        filtered_runs = [
            r for r in runs
            if not (r.get('repo') == TARGET_REPO and
                    r.get('issue') is not None and
                    r['issue'] in pf_issue_numbers)
        ]
        filtered_problem = dict(problem, runs=filtered_runs)

        existing = marker_to_issues.get(prob_key, [])
        open_issues = [i for i in existing if i.get('state') == 'open']

        if open_issues:
            # Update the existing open issue's runs comment
            _update_open_issue(open_issues[0], filtered_problem, fr, job, dry_run, file_errors)
            continue

        # Determine closed-issue disposition
        closed_issues = sorted(
            [i for i in existing if i.get('state') == 'closed'],
            key=lambda i: i.get('closed_at') or '',
            reverse=True
        )
        most_recent_closed = closed_issues[0] if closed_issues else None

        if most_recent_closed:
            state_reason = most_recent_closed.get('state_reason') or ''
            if state_reason in ('not_planned', 'duplicate'):
                continue  # muted

            if state_reason == 'completed':
                closed_at = most_recent_closed.get('closed_at') or ''
                post_close_runs = [
                    r for r in filtered_runs
                    if r.get('start_time', '') > closed_at
                ]
                closed_url = most_recent_closed.get('html_url', '')
                if not _meets_threshold(post_close_runs, filtered_problem, min_runs):
                    continue
                new_candidates.append((filtered_problem, post_close_runs, closed_url))
                continue

        # No existing issue: check threshold
        if not _meets_threshold(filtered_runs, filtered_problem, min_runs):
            continue

        new_candidates.append((filtered_problem, filtered_runs, None))

    # Apply limits to new candidates: sort by run count desc
    new_candidates.sort(key=lambda t: len(t[1]), reverse=True)

    for filtered_problem, candidate_runs, closed_url in new_candidates:
        if open_pf_count >= max_open:
            held_back.append(filtered_problem['key'])
            continue
        if filed_count >= max_new_per_sweep:
            held_back.append(filtered_problem['key'])
            continue

        prob_to_file = dict(filtered_problem, runs=candidate_runs)
        result = _file_new_issue(
            prob_to_file, fr, repo_visibility_cache, repos, dry_run, file_errors,
            closed_url=closed_url
        )
        if result is not None:
            filed_count += 1
            open_pf_count += 1

    step_entry = {
        'step': 'file_issues',
        'status': 'error' if file_errors else 'ok',
        'filed': filed_count,
    }
    if held_back:
        step_entry['held_back'] = held_back
    if file_errors:
        step_entry['errors'] = file_errors  # strings, for issue-level context
        errors.extend(
            _make_error('file_issues', 'issue_write_failed', e, 'Check GitHub API access')
            for e in file_errors
        )
    steps.append(step_entry)

    _emit_log(run_id, timestamp, steps, errors, args.log_file)
    sys.exit(1 if errors else 0)


if __name__ == '__main__':
    main()
