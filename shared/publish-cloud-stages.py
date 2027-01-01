#!/usr/bin/env python3
"""Publish finished stages from a cloud worker's work branch to the feature branch.

Usage: publish-cloud-stages.py <repo> <base_branch> <epic_key> <issue_number>

Reads the current session record, finds new commits on the work branch not on
the feature branch, validates and publishes them one stage at a time.

Exit codes:
  0 — success (stages published, needs-input applied, or nothing to publish)
  1 — network/GitHub error; keep the claim, retry on next run
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

SHARED = Path(__file__).resolve().parent
sys.path.insert(0, str(SHARED))

from git_helpers import find_script, git, git_check, git_identity_env, clone_repo  # noqa: E402
import worker_session  # noqa: E402

EPIC_STAGE_RE = re.compile(r"^Epic-Stage:\s+(.+)$", re.MULTILINE)


def _epic_stage_trailers(commit_body: str, epic_key: str) -> list:
    """Return stage numbers from Epic-Stage trailers matching this epic."""
    stages = []
    for m in EPIC_STAGE_RE.finditer(commit_body):
        value = m.group(1).strip()
        prefix = f"{epic_key}/"
        if value.startswith(prefix):
            try:
                stages.append(int(value[len(prefix):]))
            except ValueError:
                pass
    return stages


def _stages_on_ref(clone_dir: str, ref: str, epic_key: str) -> set:
    """Return stage numbers with Epic-Stage trailers for this epic in a git ref's history."""
    result = git(["log", "--format=%B", ref], cwd=clone_dir)
    stages = set()
    for m in EPIC_STAGE_RE.finditer(result.stdout):
        value = m.group(1).strip()
        prefix = f"{epic_key}/"
        if value.startswith(prefix):
            try:
                stages.add(int(value[len(prefix):]))
            except ValueError:
                pass
    return stages


def _get_first_unchecked(repo: str, issue_number: str) -> object:
    """Return first unchecked stage number, or None if all done. Raises RuntimeError on GH failure."""
    result = subprocess.run(
        [find_script("gh-checklist.sh"), "first-unchecked", repo, issue_number],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"gh-checklist.sh first-unchecked failed (exit {result.returncode}): "
            f"{result.stderr.strip()[-300:]}"
        )
    val = result.stdout.strip()
    return int(val) if val else None


def _get_checklist_count(repo: str, issue_number: str) -> int:
    """Return total number of stages in the checklist. Raises RuntimeError on GH failure."""
    result = subprocess.run(
        [find_script("gh-checklist.sh"), "count", repo, issue_number],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"gh-checklist.sh count failed (exit {result.returncode}): "
            f"{result.stderr.strip()[-300:]}"
        )
    return int(result.stdout.strip())


def _run_complete_stage(repo: str, base_branch: str, epic_key: str,
                        issue_number: str, stage_num: int) -> dict:
    """Run complete-stage.sh. Returns its JSON output. Raises RuntimeError on non-zero exit."""
    result = subprocess.run(
        [find_script("complete-stage.sh"), repo, base_branch, epic_key,
         issue_number, str(stage_num)],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(
            f"complete-stage.sh failed for stage {stage_num} (exit {result.returncode}): "
            f"{result.stderr.strip()[-300:]}"
        )
    return json.loads(result.stdout.strip())


def _apply_needs_input(repo: str, issue_number: str, message: str) -> None:
    """Call apply-needs-input.sh. Warns on failure."""
    result = subprocess.run(
        [find_script("apply-needs-input.sh"), repo, issue_number, message],
        capture_output=True, text=True, timeout=60
    )
    if result.returncode != 0:
        print(
            f"WARNING: apply-needs-input.sh failed: {result.stderr.strip()[-200:]}",
            file=sys.stderr
        )


def _release_claim(repo: str, issue_number: str) -> None:
    """Best-effort stage claim release."""
    subprocess.run(
        [find_script("gh-claim-stage.sh"), "release", repo, issue_number],
        capture_output=True, text=True, timeout=30, check=False
    )


def _post_comment(repo: str, issue_number: str, body: str) -> None:
    """Post a comment to the GH issue. Warns on failure."""
    result = subprocess.run(
        ["gh", "api", "--method", "POST",
         f"/repos/wcjordan/{repo}/issues/{issue_number}/comments",
         "-f", f"body={body}"],
        capture_output=True, text=True, timeout=30
    )
    if result.returncode != 0:
        print(
            f"WARNING: could not post comment: {result.stderr.strip()[-200:]}",
            file=sys.stderr
        )


def _branch_exists_remote(clone_dir: str, branch: str) -> bool:
    """Check if a branch exists on the remote."""
    result = git(["ls-remote", "--heads", "origin", branch], cwd=clone_dir)
    return bool(result.stdout.strip())


def _publish(clone_dir, repo, base_branch, epic_key, issue_number,
             feature_branch, work_branch, first_unticked, session_url):
    """Core publish logic. Returns (exit_code, stages_remain).

    stages_remain=True means stages are still outstanding after this call and
    the caller should run the stalled-session check.
    stages_remain=False means either all done, needs-input was applied (claim
    already released), or a hard error occurred.
    """
    git_env = git_identity_env()

    # Checkout feature branch
    try:
        git_check(["checkout", "-b", feature_branch, f"origin/{feature_branch}"],
                  cwd=clone_dir)
    except RuntimeError as e:
        print(f"publish-cloud-stages: could not checkout {feature_branch}: {e}", file=sys.stderr)
        return 1, False

    # Step 3: Check if first_unticked stage is already on the feature branch (retry case).
    already_on_feature = _stages_on_ref(clone_dir, "HEAD", epic_key)
    next_stage = first_unticked

    if next_stage in already_on_feature:
        # Previous run pushed but didn't tick — complete it now.
        try:
            cs_result = _run_complete_stage(
                repo, base_branch, epic_key, issue_number, next_stage
            )
        except RuntimeError as e:
            print(
                f"publish-cloud-stages: complete-stage failed for stage {next_stage}: {e}",
                file=sys.stderr
            )
            return 1, False
        print(f"Completed tick for already-pushed stage {next_stage} of {epic_key}", flush=True)
        if cs_result.get("all_done"):
            _release_claim(repo, issue_number)
            return 0, False
        # Re-read first unchecked
        try:
            next_stage = _get_first_unchecked(repo, issue_number)
        except RuntimeError as e:
            print(f"publish-cloud-stages: {e}", file=sys.stderr)
            return 1, False
        if next_stage is None:
            _release_claim(repo, issue_number)
            return 0, False
        # Refresh what's on feature branch
        already_on_feature = _stages_on_ref(clone_dir, "HEAD", epic_key)

    # Step 4: List commits on work branch not on feature branch (oldest first).
    # --first-parent excludes commits pulled in via merges (e.g. merged base branch).
    result = git(
        ["log", "--format=%H", "--first-parent",
         f"origin/{feature_branch}..origin/{work_branch}", "--reverse"],
        cwd=clone_dir
    )
    new_commits = [h.strip() for h in result.stdout.splitlines() if h.strip()]

    if not new_commits:
        return 0, True

    # Step 5: Validate commits and build ordered list of stages to publish.
    try:
        checklist_count = _get_checklist_count(repo, issue_number)
    except RuntimeError as e:
        print(f"publish-cloud-stages: {e}", file=sys.stderr)
        return 1, False

    stages_to_publish = []  # [(commit_hash, stage_num), ...]
    invalid_reason = None

    for commit_hash in new_commits:
        body = git(["log", "-1", "--format=%B", commit_hash], cwd=clone_dir).stdout
        parent_line = git(["log", "-1", "--format=%P", commit_hash], cwd=clone_dir).stdout.strip()
        parents = [p for p in parent_line.split() if p]

        if len(parents) != 1:
            invalid_reason = (
                f"commit {commit_hash[:12]} is a merge commit ({len(parents)} parents)"
            )
            break

        stage_trailers = _epic_stage_trailers(body, epic_key)
        if len(stage_trailers) != 1:
            invalid_reason = (
                f"commit {commit_hash[:12]} has {len(stage_trailers)} "
                f"Epic-Stage trailer(s) for {epic_key} (expected 1)"
            )
            break

        stage_num = stage_trailers[0]

        if stage_num in already_on_feature:
            continue

        if stage_num > checklist_count:
            invalid_reason = (
                f"commit {commit_hash[:12]} has Epic-Stage {epic_key}/{stage_num} "
                f"but checklist only has {checklist_count} stage(s)"
            )
            break

        expected = next_stage + len(stages_to_publish)
        if stage_num != expected:
            if stage_num < expected:
                invalid_reason = (
                    f"commit {commit_hash[:12]} repeats stage {stage_num} "
                    f"(expected {expected})"
                )
            else:
                invalid_reason = (
                    f"commit {commit_hash[:12]} has stage {stage_num} "
                    f"but expected {expected} (out of order or gap)"
                )
            break

        stages_to_publish.append((commit_hash, stage_num))

    # Step 6: Publish each valid stage (fast-forward if possible, else cherry-pick).
    for commit_hash, stage_num in stages_to_publish:
        ff = git(["merge", "--ff-only", commit_hash], cwd=clone_dir)
        if ff.returncode != 0:
            cp = git(["cherry-pick", commit_hash], cwd=clone_dir, env=git_env)
            if cp.returncode != 0:
                git(["cherry-pick", "--abort"], cwd=clone_dir)
                msg = (
                    f"Cherry-pick conflict publishing stage {stage_num} for {epic_key} "
                    f"from work branch {work_branch}. "
                    f"Resolve manually or answer in the cloud session: {session_url}"
                )
                _apply_needs_input(repo, issue_number, msg)
                return 0, False

        try:
            git_check(["push", "origin", feature_branch], cwd=clone_dir, env=git_env)
        except RuntimeError as e:
            print(
                f"publish-cloud-stages: push failed for stage {stage_num}: {e}",
                file=sys.stderr
            )
            return 1, False

        try:
            cs_result = _run_complete_stage(
                repo, base_branch, epic_key, issue_number, stage_num
            )
        except RuntimeError as e:
            print(
                f"publish-cloud-stages: complete-stage failed for stage {stage_num}: {e}",
                file=sys.stderr
            )
            return 1, False

        print(f"Published stage {stage_num} for {epic_key}", flush=True)

        if cs_result.get("all_done"):
            _release_claim(repo, issue_number)
            return 0, False

    # Handle invalid commit if any (valid prefix already published above).
    if invalid_reason:
        msg = (
            f"Validation error for {epic_key}: {invalid_reason}. "
            f"Cloud session: {session_url}"
        )
        _apply_needs_input(repo, issue_number, msg)
        return 0, False

    return 0, True


def _parse_iso_utc(ts: str) -> datetime:
    """Parse an ISO 8601 timestamp and return a UTC-aware datetime."""
    if not ts:
        return datetime.min.replace(tzinfo=timezone.utc)
    dt = datetime.fromisoformat(ts.replace("Z", "+00:00"))
    return dt.astimezone(timezone.utc)


def _get_latest_work_commit_time(clone_dir: str, work_branch: str) -> str | None:
    """Return the committer timestamp of the latest commit on work_branch, in ISO 8601 UTC."""
    result = git(["log", "-1", "--format=%cI", f"origin/{work_branch}"], cwd=clone_dir)
    ts = result.stdout.strip()
    if not ts:
        return None
    return _parse_iso_utc(ts).strftime("%Y-%m-%dT%H:%M:%SZ")


def _check_stalled_session(
    clone_dir: str,
    repo: str,
    epic_key: str,
    issue_number: str,
    work_branch: str,
    record: dict,
    first_unticked: int,
    stalled_hours: float,
    max_attempts: int,
) -> None:
    """Decide what to do with the claim when stages remain after publishing.

    Case 1: needs-input is set → do nothing.
    Case 2: needs-input was added after last activity and has since been removed → release claim.
    Case 3: last activity is over stalled_hours ago → handle stalled session.
    Case 4: session is still working → do nothing.

    Raises RuntimeError if GitHub could not be read (caller exits 1, keeping the claim).
    """
    latest_commit_time = _get_latest_work_commit_time(clone_dir, work_branch)
    record_time = record.get("_comment_created_at", "")
    if latest_commit_time and latest_commit_time > record_time:
        last_activity = latest_commit_time
    else:
        last_activity = record_time

    # Raises RuntimeError on GH failure — caller must propagate.
    is_set, last_added_at, last_removed_at = worker_session.needs_input_timeline(
        repo, int(issue_number)
    )

    # Case 1: needs-input is currently set — a person has to answer.
    if is_set:
        return

    # Case 2: needs-input was added after last activity and has since been removed.
    if (last_added_at and last_removed_at
            and last_added_at >= last_activity
            and last_removed_at > last_added_at):
        _release_claim(repo, issue_number)
        return

    # Case 3: last activity is over stalled_hours ago — session has stopped.
    stalled_threshold = datetime.now(timezone.utc) - timedelta(hours=stalled_hours)
    last_activity_dt = _parse_iso_utc(last_activity)
    if last_activity_dt < stalled_threshold:
        since_time = last_removed_at or ""
        all_recs = worker_session.all_session_records(repo, int(issue_number))
        count = sum(
            1 for r in all_recs
            if r.get("status") != "failed"
            and r.get("start_stage") == first_unticked
            and r.get("_comment_created_at", "") >= since_time
        )

        session_url = record.get("session_url", "")
        if count < max_attempts:
            comment = (
                f"Cloud worker session stalled for `{epic_key}`. "
                f"A new session will continue from stage {first_unticked}. "
                f"Last session: {session_url}. "
                f"You may want to archive the old session if it is still open."
            )
            _post_comment(repo, issue_number, comment)
            _release_claim(repo, issue_number)
        else:
            msg = (
                f"{count} cloud worker session(s) have stopped on stage {first_unticked} "
                f"of `{epic_key}`. "
                f"Please investigate and remove the `needs-input` label to allow new attempts. "
                f"Last session: {session_url}."
            )
            _apply_needs_input(repo, issue_number, msg)
        return

    # Case 4: session is still working — do nothing.


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo")
    parser.add_argument("base_branch")
    parser.add_argument("epic_key")
    parser.add_argument("issue_number")
    parser.add_argument("--stalled-hours", type=float, default=3.0,
                        help="Hours of inactivity before a session is considered stalled")
    parser.add_argument("--max-attempts", type=int, default=2,
                        help="Max stalled sessions on a stage before asking for input")
    args = parser.parse_args()

    repo = args.repo
    base_branch = args.base_branch
    epic_key = args.epic_key
    issue_number = args.issue_number
    stalled_hours = args.stalled_hours
    max_attempts = args.max_attempts
    feature_branch = f"feature/{epic_key}"

    dry_run = os.environ.get("MAJORDOMO_DRY_RUN") == "1"
    if dry_run:
        print(
            f"[dry-run] would publish cloud stages for {repo}#{issue_number} ({epic_key})"
        )
        sys.exit(0)

    # Get current session record.
    try:
        record = worker_session.current_record(repo, int(issue_number))
    except RuntimeError as e:
        print(f"publish-cloud-stages: could not read session record: {e}", file=sys.stderr)
        sys.exit(1)

    if record is None:
        sys.exit(0)

    work_branch = record.get("branch", "")
    session_url = record.get("session_url", "")

    # Get first unticked stage.
    try:
        first_unticked = _get_first_unchecked(repo, issue_number)
    except RuntimeError as e:
        print(f"publish-cloud-stages: {e}", file=sys.stderr)
        sys.exit(1)

    if first_unticked is None:
        sys.exit(0)

    # Clone repo and fetch both branches.
    work_dir = tempfile.mkdtemp(prefix=f"cloud-stages-{epic_key}-")
    try:
        clone_dir = os.path.join(work_dir, repo)
        try:
            clone_repo(repo, clone_dir)
        except RuntimeError as e:
            print(f"publish-cloud-stages: clone failed: {e}", file=sys.stderr)
            sys.exit(1)

        try:
            git_check(["fetch", "origin", feature_branch], cwd=clone_dir)
        except RuntimeError as e:
            print(
                f"publish-cloud-stages: could not fetch {feature_branch}: {e}",
                file=sys.stderr
            )
            sys.exit(1)

        if not _branch_exists_remote(clone_dir, work_branch):
            # Session hasn't pushed anything yet.
            sys.exit(0)

        try:
            git_check(["fetch", "origin", work_branch], cwd=clone_dir)
        except RuntimeError as e:
            print(
                f"publish-cloud-stages: could not fetch {work_branch}: {e}",
                file=sys.stderr
            )
            sys.exit(1)

        exit_code, stages_remain = _publish(
            clone_dir, repo, base_branch, epic_key, issue_number,
            feature_branch, work_branch, first_unticked, session_url
        )

        if exit_code != 0:
            sys.exit(exit_code)

        if stages_remain:
            try:
                # Re-read first_unticked after any publishing in this run.
                current_unticked = _get_first_unchecked(repo, issue_number)
            except RuntimeError as e:
                print(f"publish-cloud-stages: {e}", file=sys.stderr)
                sys.exit(1)
            if current_unticked is not None:
                try:
                    _check_stalled_session(
                        clone_dir, repo, epic_key, issue_number,
                        work_branch, record, current_unticked,
                        stalled_hours, max_attempts,
                    )
                except RuntimeError as e:
                    print(
                        f"publish-cloud-stages: stalled session check failed for "
                        f"{repo}#{issue_number}: {e}",
                        file=sys.stderr
                    )
                    sys.exit(1)

        sys.exit(0)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
