#!/usr/bin/env python3
"""Launch a cloud worker session for an epic.

Usage: launch-cloud-worker.py <repo> <base_branch> <epic_key> <issue_number> <start_stage>

The caller already holds the stage-in-progress claim. Exit codes tell the caller
what to do with it:

  0 - Session started; caller keeps the claim
  1 - Not started; safe to retry; caller releases the claim
  3 - Merge conflict with base branch; caller must call apply-needs-input.sh
  4 - Trigger timed out; session may be running; caller keeps the claim
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

SHARED = Path(__file__).resolve().parent
sys.path.insert(0, str(SHARED))

from git_helpers import (  # noqa: E402
    find_script,
    git_check,
    git_identity_env,
    clone_repo,
)
import worker_session  # noqa: E402


def _post_comment(repo: str, issue_number: str, body: str) -> dict:
    """POST a comment on a GH issue. Returns the comment dict."""
    proc = subprocess.run(
        ["gh", "api", "--method", "POST",
         f"/repos/wcjordan/{repo}/issues/{issue_number}/comments",
         "-f", f"body={body}"],
        capture_output=True, text=True, timeout=30
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"gh api POST comment failed: {proc.stderr.strip()[-300:]}"
        )
    return json.loads(proc.stdout)


def _edit_comment(repo: str, comment_id: int, body: str) -> None:
    """PATCH a GH issue comment. Best-effort: warns on failure."""
    proc = subprocess.run(
        ["gh", "api", "--method", "PATCH",
         f"/repos/wcjordan/{repo}/issues/comments/{comment_id}",
         "-f", f"body={body}"],
        capture_output=True, text=True, timeout=30
    )
    if proc.returncode != 0:
        print(
            f"WARNING: could not edit comment {comment_id}: {proc.stderr.strip()[-200:]}",
            file=sys.stderr
        )


def _build_failed_body(epic_key: str, branch: str, start_stage: int) -> str:
    record = {
        "epic_key": epic_key,
        "branch": branch,
        "start_stage": start_stage,
        "session_url": "",
        "status": "failed",
    }
    return (
        f"Cloud worker session failed to start for `{epic_key}` from stage {start_stage}.\n\n"
        f"{worker_session.RECORD_PREFIX} {json.dumps(record)} {worker_session.RECORD_SUFFIX}"
    )


def _build_started_body(epic_key: str, branch: str, start_stage: int, session_url: str) -> str:
    record = {
        "epic_key": epic_key,
        "branch": branch,
        "start_stage": start_stage,
        "session_url": session_url,
        "status": "started",
    }
    return (
        f"Cloud worker session started for `{epic_key}` from stage {start_stage}.\n\n"
        f"{worker_session.RECORD_PREFIX} {json.dumps(record)} {worker_session.RECORD_SUFFIX}"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo")
    parser.add_argument("base_branch")
    parser.add_argument("epic_key")
    parser.add_argument("issue_number")
    parser.add_argument("start_stage", type=int)
    args = parser.parse_args()

    repo = args.repo
    base_branch = args.base_branch
    epic_key = args.epic_key
    issue_number = args.issue_number
    start_stage = args.start_stage
    feature_branch = f"feature/{epic_key}"

    dry_run = os.environ.get("MAJORDOMO_DRY_RUN") == "1"
    if dry_run:
        print(
            f"[dry-run] would launch cloud worker for {repo}#{issue_number} "
            f"({epic_key}) stage {start_stage}"
        )
        sys.exit(0)

    # Step 1: For stage 1, clone the repo, merge the base branch, and push.
    if start_stage == 1:
        git_env = git_identity_env()
        work_dir = tempfile.mkdtemp(prefix=f"cloud-worker-{epic_key}-")
        try:
            clone_dir = os.path.join(work_dir, repo)
            clone_repo(repo, clone_dir)
            git_check(["checkout", feature_branch], cwd=clone_dir)
            git_check(["fetch", "origin", base_branch], cwd=clone_dir)

            merge_result = subprocess.run(
                ["git", "merge", f"origin/{base_branch}",
                 "-m", (f"chore: merge {base_branch} into {feature_branch} "
                        "before first implementation stage")],
                capture_output=True, text=True, cwd=clone_dir, env=git_env
            )
            if merge_result.returncode != 0:
                print(
                    f"launch-cloud-worker: merge conflict merging {base_branch} "
                    f"into {feature_branch}: {merge_result.stderr.strip()[-300:]}",
                    file=sys.stderr
                )
                sys.exit(3)

            git_check(["push", "origin", feature_branch], cwd=clone_dir, env=git_env)

        except RuntimeError as e:
            print(f"launch-cloud-worker: {e}", file=sys.stderr)
            sys.exit(1)
        finally:
            shutil.rmtree(work_dir, ignore_errors=True)

    # Step 2: Post the session record before starting the trigger.
    branch = worker_session.build_branch_name(epic_key)
    comment_body = _build_started_body(epic_key, branch, start_stage, "")

    try:
        comment = _post_comment(repo, issue_number, comment_body)
        comment_id = comment["id"]
    except (RuntimeError, KeyError, json.JSONDecodeError) as e:
        print(f"launch-cloud-worker: could not post session record: {e}", file=sys.stderr)
        sys.exit(1)

    # Step 3: Run claude-trigger.sh --worker.
    trigger_cmd = [
        find_script("claude-trigger.sh"),
        "--worker", repo, epic_key, feature_branch, str(issue_number),
        branch, str(start_stage),
    ]
    try:
        trigger_result = subprocess.run(
            trigger_cmd, capture_output=True, text=True, timeout=120
        )
    except subprocess.TimeoutExpired:
        print(
            "launch-cloud-worker: claude-trigger.sh timed out after 120s; "
            "session may be running",
            file=sys.stderr
        )
        sys.exit(4)

    if trigger_result.returncode != 0:
        print(
            f"launch-cloud-worker: claude-trigger.sh exited {trigger_result.returncode}: "
            f"{trigger_result.stderr.strip()[-300:]}",
            file=sys.stderr
        )
        _edit_comment(repo, comment_id, _build_failed_body(epic_key, branch, start_stage))
        sys.exit(1)

    session_url = trigger_result.stdout.strip()

    # Step 4: Edit the record with the session link. Best-effort.
    _edit_comment(
        repo, comment_id,
        _build_started_body(epic_key, branch, start_stage, session_url)
    )

    sys.exit(0)


if __name__ == "__main__":
    main()
