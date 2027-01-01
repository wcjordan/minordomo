#!/usr/bin/env python3
"""Read failed runs from Jenkins and classify them into problems.

Usage: failed-runs.py [--now <iso>]

For each of the pipeline's Jenkins jobs, fetches recent builds, extracts
structured errors from their run logs, and groups them into problems.

Outputs JSON: {"problems": [...], "last_finished": {"<job>": "<iso>"}, "errors": [...]}
"""

import argparse
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import yaml

SHARED = Path(__file__).resolve().parent
JOBS = ['majordomo', 'minordomo-steps', 'minordomo-sweep']

MAX_BUILDS = 100
BUILD_DETAIL_TREE = 'description,actions[_class,parameters[name,value],causes[_class]]'

_config_override = os.environ.get('FAILED_RUNS_CONFIG_PATH', '')
CONFIG_PATH = Path(_config_override) if _config_override else SHARED / 'config.yaml'


def _load_iter_run_logs():
    spec = importlib.util.spec_from_file_location(
        'check_run_errors', SHARED / 'check-run-errors.py'
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.iter_run_logs


iter_run_logs = _load_iter_run_logs()


def _find_script(name: str) -> str:
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def _normalize_part(s: str) -> str:
    s = str(s).lower()
    s = re.sub(r'[^a-z0-9_-]', '_', s)
    return s[:40]


def _make_key(job: str, step: str, kind: str, repo: str = None) -> str:
    parts = [_normalize_part(job), _normalize_part(step), _normalize_part(kind)]
    if kind == 'worker_failed' and repo:
        parts.append(_normalize_part(repo))
    return '/'.join(parts)


def _parse_epic_key(epic_key: str, repos: list) -> tuple:
    """Return (repo, issue_number) from an EPIC_KEY, or (None, None)."""
    for repo in sorted(repos, key=len, reverse=True):
        if epic_key.startswith(repo + '-'):
            suffix = epic_key[len(repo) + 1:]
            last_dash = suffix.rfind('-')
            if last_dash >= 0 and suffix[last_dash + 1:].isdigit():
                return repo, int(suffix[last_dash + 1:])
    return None, None


def _jenkins_get(path: str, tree: str = None) -> dict:
    """Call jenkins-get.sh and return parsed JSON."""
    script = _find_script('jenkins-get.sh')
    cmd = [script, path]
    if tree:
        cmd.append(tree)
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(
            f"jenkins-get.sh returned {result.returncode} for {path}: "
            f"{result.stderr.strip()[:200]}"
        )
    return json.loads(result.stdout)


def _jenkins_get_build(path: str, tree: str):
    """Fetch one build for the walk, with 404 detection and one retry.

    Returns (build_dict, is_404, error_str):
      - (dict, False, None) on success
      - (None, True, None) on HTTP 404
      - (None, False, error_str) on two consecutive non-404 failures
    """
    script = _find_script('jenkins-get.sh')
    last_err = None
    for _ in range(2):
        result = subprocess.run([script, path, tree], capture_output=True, text=True)
        if result.returncode == 0:
            return json.loads(result.stdout), False, None
        if 'HTTP 404' in result.stderr:
            return None, True, None
        last_err = (
            f"jenkins-get.sh returned {result.returncode} for {path}: "
            f"{result.stderr.strip()[:200]}"
        )
    return None, False, last_err


def _list_builds(job: str, base_branch: str, cutoff: datetime) -> list:
    """Return the job's builds within the window, walking down by build number."""
    meta_path = f"job/{job}/job/{base_branch}/api/json"
    cutoff_ms = cutoff.timestamp() * 1000

    meta = _jenkins_get(meta_path, 'lastBuild[number]')
    last_build = meta.get('lastBuild')
    if last_build is None:
        return []

    latest_number = last_build['number']
    builds = []

    for i in range(MAX_BUILDS):
        n = latest_number - i
        if n < 1:
            break
        build_path = f"job/{job}/job/{base_branch}/{n}/api/json"
        build, is_404, err = _jenkins_get_build(build_path, 'number,url,result,timestamp,building')
        if is_404:
            continue
        if err:
            raise RuntimeError(err)

        ts_ms = build.get('timestamp', 0)
        if ts_ms < cutoff_ms:
            break

        builds.append(build)

    return builds


def _get_wfapi_stage(job: str, base_branch: str, build_number: int) -> tuple:
    """Return (stage_name, error_or_None). stage_name is 'none'/'unknown'/actual name."""
    path = f"job/{job}/job/{base_branch}/{build_number}/wfapi/describe"
    try:
        data = _jenkins_get(path)
        stages = data.get('stages', [])
        if not stages:
            return 'none', None
        for stage in stages:
            status = stage.get('status', '')
            if status not in ('SUCCESS', 'NOT_EXECUTED', 'SKIPPED'):
                return stage.get('name', 'unknown'), None
        executed = [s for s in stages if s.get('status') != 'NOT_EXECUTED']
        return ('none' if not executed else 'unknown'), None
    except Exception as e:
        return 'unknown', str(e)


def _is_timeout_aborted(actions: list) -> bool:
    """Return True if the build was aborted due to a timeout."""
    for action in actions:
        if action.get('_class') != 'jenkins.model.InterruptedBuildAction':
            continue
        for cause in action.get('causes', []):
            cls = cause.get('_class', '').lower()
            if 'timeout' in cls:
                return True
    return False


def _extract_epic_key_param(actions: list) -> str | None:
    """Extract the EPIC_KEY build parameter, if present."""
    for action in actions:
        if action.get('_class') != 'hudson.model.ParametersAction':
            continue
        for param in action.get('parameters', []):
            if param.get('name') == 'EPIC_KEY':
                return param.get('value')
    return None


def _process_job(job: str, base_branch: str, now: datetime, window_days: int,
                 repos: list) -> tuple:
    """Process one Jenkins job. Returns (problems_dict, last_finished_iso, error_or_None, warning_or_None)."""
    cutoff = now - timedelta(days=window_days)
    try:
        builds = _list_builds(job, base_branch, cutoff)
    except Exception as e:
        return {}, None, {
            'step': 'read_jenkins',
            'kind': 'jenkins_unreachable',
            'message': f"could not list builds for {job}: {e}",
            'job': job,
        }, None

    last_finished_dt = None
    candidate_builds = []

    for b in builds:
        if b.get('building'):
            continue
        ts_ms = b.get('timestamp', 0)
        ts = datetime.fromtimestamp(ts_ms / 1000, tz=timezone.utc)
        result = b.get('result')

        if last_finished_dt is None or ts > last_finished_dt:
            last_finished_dt = ts

        if result not in ('FAILURE', 'ABORTED'):
            continue
        if ts < cutoff:
            continue
        candidate_builds.append((b, ts, result))

    candidate_builds.sort(key=lambda x: x[1], reverse=True)
    candidate_builds = candidate_builds[:100]

    problems = {}
    wfapi_errors = []  # one error message per build where wfapi failed

    def _add_run(key, step, kind, retried, next_action, run_obj):
        if key not in problems:
            prob = {
                'key': key,
                'job': job,
                'step': step,
                'kind': kind,
                'runs': [],
            }
            if retried is False:
                prob['retried'] = False
            if next_action:
                prob['next'] = next_action
            problems[key] = prob
        prob = problems[key]
        # Update retried if any run has retried: false
        if retried is False:
            prob['retried'] = False
        # Dedupe by URL
        seen = {r['url'] for r in prob['runs']}
        if run_obj['url'] not in seen:
            prob['runs'].append(run_obj)

    for build, ts, result in candidate_builds:
        number = build['number']
        url = build['url']
        start_time = ts.strftime('%Y-%m-%dT%H:%M:%SZ')

        detail_path = f"job/{job}/job/{base_branch}/{number}/api/json"
        try:
            detail = _jenkins_get(detail_path, BUILD_DETAIL_TREE)
        except Exception:
            detail = {}

        description = detail.get('description') or ''
        actions = detail.get('actions') or []

        # Parse structured errors from run log in description
        structured_errors = []
        for log in iter_run_logs(description):
            for err in log.get('errors', []):
                if isinstance(err, dict) and err.get('step') and err.get('kind'):
                    structured_errors.append(err)

        # Dedupe structured errors by (step, kind) within this run
        seen_err_keys = set()
        deduped_errors = []
        for err in structured_errors:
            ek = (err['step'], err['kind'], err.get('repo', ''))
            if ek not in seen_err_keys:
                seen_err_keys.add(ek)
                deduped_errors.append(err)
        structured_errors = deduped_errors

        # Determine EPIC_KEY parameter for repo/issue on worker runs
        epic_key_param = _extract_epic_key_param(actions)
        run_repo, run_issue = None, None
        if epic_key_param:
            run_repo, run_issue = _parse_epic_key(epic_key_param, repos)

        def make_run(message=None):
            obj = {
                'number': number,
                'url': url,
                'start_time': start_time,
            }
            if message is not None:
                obj['message'] = message
            if run_repo:
                obj['repo'] = run_repo
            if run_issue is not None:
                obj['issue'] = run_issue
            return obj

        if result == 'ABORTED':
            is_timeout = _is_timeout_aborted(actions)
            outcome = 'timed_out' if is_timeout else 'aborted'
            stage_name, wfapi_err = _get_wfapi_stage(job, base_branch, number)
            if wfapi_err:
                wfapi_errors.append(wfapi_err)
            key = _make_key(job, stage_name, outcome)
            _add_run(key, _normalize_part(stage_name), outcome, None, None, make_run())

            for err in structured_errors:
                step_n = _normalize_part(err['step'])
                kind_n = _normalize_part(err['kind'])
                repo_for_key = err.get('repo') if err['kind'] == 'worker_failed' else None
                ekey = _make_key(job, err['step'], err['kind'], repo_for_key)
                _add_run(ekey, step_n, kind_n, err.get('retried'), err.get('next'),
                         make_run(err.get('message')))

        elif result == 'FAILURE':
            if structured_errors:
                for err in structured_errors:
                    step_n = _normalize_part(err['step'])
                    kind_n = _normalize_part(err['kind'])
                    repo_for_key = err.get('repo') if err['kind'] == 'worker_failed' else None
                    ekey = _make_key(job, err['step'], err['kind'], repo_for_key)
                    _add_run(ekey, step_n, kind_n, err.get('retried'), err.get('next'),
                             make_run(err.get('message')))
            else:
                stage_name, wfapi_err = _get_wfapi_stage(job, base_branch, number)
                if wfapi_err:
                    wfapi_errors.append(wfapi_err)
                key = _make_key(job, stage_name, 'failed')
                _add_run(key, _normalize_part(stage_name), 'failed', None, None, make_run())

    last_finished_iso = (
        last_finished_dt.strftime('%Y-%m-%dT%H:%M:%SZ') if last_finished_dt else None
    )
    wfapi_warning = None
    if wfapi_errors:
        wfapi_warning = {
            'job': job,
            'builds': len(wfapi_errors),
            'first_error': wfapi_errors[0],
        }
    return problems, last_finished_iso, None, wfapi_warning


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--now', help='current UTC time (ISO 8601, for testing)')
    args = parser.parse_args()

    if args.now:
        now = datetime.fromisoformat(args.now.replace('Z', '+00:00'))
        if now.tzinfo is None:
            now = now.replace(tzinfo=timezone.utc)
    else:
        now = datetime.now(timezone.utc)

    try:
        with open(CONFIG_PATH) as f:
            config = yaml.safe_load(f)
        repos = [p['repo'] for p in config.get('projects', []) if 'repo' in p]
        window_days = config.get('failure_issues', {}).get('window_days', 1)
        base_branch = os.environ.get('BASE_BRANCH', config.get('base_branch', 'main'))
    except Exception as e:
        result = {
            'problems': [],
            'last_finished': {},
            'errors': [{'step': 'load_config', 'kind': 'config_load_failed', 'message': str(e)}],
        }
        print(json.dumps(result))
        sys.exit(1)

    all_problems = {}
    last_finished = {}
    errors = []
    warnings = []

    for job in JOBS:
        problems, lf_iso, err, warn = _process_job(job, base_branch, now, window_days, repos)
        all_problems.update(problems)
        if lf_iso:
            last_finished[job] = lf_iso
        if err:
            errors.append(err)
        if warn:
            warnings.append(warn)

    result = {
        'problems': list(all_problems.values()),
        'last_finished': last_finished,
        'warnings': warnings,
        'errors': errors,
    }
    print(json.dumps(result))
    sys.exit(1 if errors else 0)


if __name__ == '__main__':
    main()
