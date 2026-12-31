#!/usr/bin/env python3
"""Finalize an epic: run Claude to write the PR title and body, clean up planning docs, mark PR ready.

Usage: run-finalizer.py [--dry-run] <repo> <base_branch> <epic_key> <issue_number>

With --dry-run: sets MAJORDOMO_DRY_RUN=1, runs Claude but stops after validating its output
(step 5), and prints the title, body, and doc changes without pushing anything.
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
PROMPT_PATH = SHARED.parent / "majordomo" / "finalize-prompt.md"

CRED_PREFIXES = ("GH_TOKEN", "GH_APP", "JENKINS_API_KEY", "DISCORD_WEBHOOK_URL", "CLAUDE_ROUTINE_")


def _find_script(name: str) -> str:
    """Resolve a script name via PATH first, then fall back to SHARED/name."""
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def _filtered_env() -> dict:
    """Return a copy of os.environ with credential variables removed."""
    return {k: v for k, v in os.environ.items()
            if not any(k == p or k.startswith(p) for p in CRED_PREFIXES)}


def _git(args: list, cwd: str, env: dict = None) -> subprocess.CompletedProcess:
    return subprocess.run(["git"] + args, capture_output=True, text=True,
                          cwd=cwd, env=env or os.environ.copy())


def _git_check(args: list, cwd: str, env: dict = None) -> str:
    result = _git(args, cwd, env)
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def _git_identity_env() -> dict:
    """Build an env dict with git identity, inheriting os.environ."""
    env = os.environ.copy()
    root_domain = os.environ.get("ROOT_DOMAIN", "minordomo.local")
    git_email = f"{root_domain.split('.')[0]}@gmail.com"
    env["GIT_AUTHOR_NAME"] = "minordomo"
    env["GIT_COMMITTER_NAME"] = "minordomo"
    env["GIT_AUTHOR_EMAIL"] = git_email
    env["GIT_COMMITTER_EMAIL"] = git_email
    return env


def _changed_files(clone_dir: str) -> list:
    """Return a list of all changed/untracked files relative to clone_dir."""
    result = _git(["status", "--porcelain"], cwd=clone_dir)
    files = []
    for line in result.stdout.splitlines():
        if len(line) >= 3:
            files.append(line[3:].strip())
    return files


def _is_allowed_path(path: str) -> bool:
    """Return True if path is in the allowed set for doc changes."""
    if path in ("README.md", "CLAUDE.md"):
        return True
    if path.startswith("docs/") and not path.startswith("docs/planning/") \
            and not path.startswith("docs/research/"):
        return True
    return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("repo")
    parser.add_argument("base_branch")
    parser.add_argument("epic_key")
    parser.add_argument("issue_number")
    args = parser.parse_args()

    dry_run = args.dry_run
    repo = args.repo
    base_branch = args.base_branch
    epic_key = args.epic_key
    issue_number = args.issue_number

    # Step 1: verify trusted edit
    verify_cmd = [_find_script("gh-verify-trusted-edit.sh"), repo, issue_number]
    result = subprocess.run(verify_cmd, capture_output=True, text=True)
    if result.returncode != 0:
        print(f"run-finalizer: gh-verify-trusted-edit.sh failed: {result.stderr.strip()}",
              file=sys.stderr)
        sys.exit(1)

    work_dir = tempfile.mkdtemp(prefix=f"finalizer-{epic_key}-")
    try:
        _run_finalizer(repo, base_branch, epic_key, issue_number, dry_run, work_dir)
    except (RuntimeError, subprocess.TimeoutExpired) as e:
        print(f"run-finalizer: {e}", file=sys.stderr)
        shutil.rmtree(work_dir, ignore_errors=True)
        sys.exit(1)
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


def _run_finalizer(repo: str, base_branch: str, epic_key: str, issue_number: str,
                   dry_run: bool, work_dir: str) -> None:
    feature_branch = f"feature/{epic_key}"

    # Step 2: clone the repo and check out the feature branch
    clone_dir = os.path.join(work_dir, repo)
    result = subprocess.run(
        ["gh", "repo", "clone", f"wcjordan/{repo}", clone_dir],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(f"gh repo clone failed: {result.stderr.strip()[-500:]}")

    _git_check(["checkout", feature_branch], cwd=clone_dir)

    # Step 3: write input files outside the clone
    io_dir = os.path.join(work_dir, "io")
    os.makedirs(io_dir, exist_ok=True)

    # Fetch issue details
    issue_result = subprocess.run(
        ["gh", "api", f"/repos/wcjordan/{repo}/issues/{issue_number}"],
        capture_output=True, text=True, timeout=30
    )
    if issue_result.returncode != 0:
        raise RuntimeError(
            f"gh api issue fetch failed: {issue_result.stderr.strip()[-300:]}"
        )
    issue_data = json.loads(issue_result.stdout)
    issue_title = issue_data.get("title", "")
    issue_url = (issue_data.get("html_url")
                 or f"https://github.com/wcjordan/{repo}/issues/{issue_number}")
    issue_body = issue_data.get("body", "") or ""

    with open(os.path.join(io_dir, "issue-title.txt"), "w") as f:
        f.write(issue_title)
    with open(os.path.join(io_dir, "issue-url.txt"), "w") as f:
        f.write(issue_url)
    with open(os.path.join(io_dir, "issue-body.txt"), "w") as f:
        f.write(issue_body)

    # Gather commit messages since base_branch
    commits_result = _git(
        ["log", f"origin/{base_branch}..HEAD", "--format=%s%n%b%n---"],
        cwd=clone_dir
    )
    with open(os.path.join(io_dir, "commit-messages.txt"), "w") as f:
        f.write(commits_result.stdout)

    # Step 4: run claude -p
    prompt_text = PROMPT_PATH.read_text()
    head_before = _git_check(["rev-parse", "HEAD"], cwd=clone_dir).strip()

    git_env = _git_identity_env()
    claude_env = _filtered_env()
    for k in ("GIT_AUTHOR_NAME", "GIT_COMMITTER_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_EMAIL"):
        claude_env[k] = git_env[k]
    if dry_run:
        claude_env["MAJORDOMO_DRY_RUN"] = "1"

    output_file = os.path.join(work_dir, "claude-output.json")
    claude_cmd = [
        "claude", "-p", prompt_text,
        "--add-dir", io_dir,
        "--output-format", "json",
    ]
    claude_result = subprocess.run(
        claude_cmd,
        capture_output=True, text=True,
        cwd=clone_dir,
        timeout=900,  # 15 minutes
        env=claude_env,
    )
    if claude_result.stdout:
        with open(output_file, "w") as f:
            f.write(claude_result.stdout)
        try:
            subprocess.run(
                ["python3", _find_script("report-token-usage.py"), output_file],
                cwd=clone_dir, timeout=10,
            )
        except Exception:
            pass

    if claude_result.returncode != 0:
        raise RuntimeError(
            f"claude exited {claude_result.returncode}: {claude_result.stderr.strip()[-300:]}"
        )

    # Step 5: check the result
    title_path = os.path.join(io_dir, "pr-title.txt")
    body_path = os.path.join(io_dir, "pr-body.txt")

    if not os.path.exists(title_path):
        raise RuntimeError("Claude did not write pr-title.txt")
    if not os.path.exists(body_path):
        raise RuntimeError("Claude did not write pr-body.txt")

    pr_title = Path(title_path).read_text().strip()
    pr_body = Path(body_path).read_text()

    title_lines = [l for l in pr_title.splitlines() if l.strip()]
    if len(title_lines) != 1 or not title_lines[0].strip():
        raise RuntimeError(
            f"pr-title.txt must be exactly one non-empty line, got: {pr_title!r}"
        )

    if "## Summary" not in pr_body or "## What was delivered" not in pr_body:
        raise RuntimeError(
            "pr-body.txt must contain both '## Summary' and '## What was delivered' sections"
        )

    if len(pr_title) > 72:
        print(f"WARNING: PR title is {len(pr_title)} characters (over 72): {pr_title!r}",
              file=sys.stderr)

    # Undo any commits Claude made, keeping changes staged
    head_after = _git_check(["rev-parse", "HEAD"], cwd=clone_dir).strip()
    if head_after != head_before:
        _git_check(["reset", "--soft", head_before], cwd=clone_dir)

    # Validate only allowed files changed (tracked changes + untracked new files)
    changed_files = _changed_files(clone_dir)
    forbidden = [f for f in changed_files if not _is_allowed_path(f)]

    if forbidden:
        # Reset any changes Claude made
        _git(["checkout", "HEAD", "--", "."], cwd=clone_dir)
        raise RuntimeError(
            f"Claude modified files outside the allowed set: {forbidden}"
        )

    if dry_run:
        print(f"Title: {pr_title}")
        print(f"\nBody:\n{pr_body}")
        if changed_files:
            print(f"\nDoc changes: {sorted(changed_files)}")
        else:
            print("\nNo doc changes.")
        return

    # Step 6: commit any doc changes, then remove planning docs (which also pushes)
    if changed_files:
        _git_check(["add"] + sorted(changed_files), cwd=clone_dir, env=git_env)
        commit_msg_path = os.path.join(work_dir, "commit-msg.txt")
        with open(commit_msg_path, "w") as f:
            f.write(f"docs: finalize epic {epic_key}")
        _git_check(["commit", "-F", commit_msg_path], cwd=clone_dir, env=git_env)

    remove_docs_result = subprocess.run(
        [_find_script("remove-planning-docs.sh"), clone_dir, epic_key],
        capture_output=True, text=True, env=git_env
    )
    if remove_docs_result.returncode != 0:
        raise RuntimeError(
            f"remove-planning-docs.sh failed: {remove_docs_result.stderr.strip()[-300:]}"
        )

    # Step 7: finalize the PR
    final_body_path = os.path.join(work_dir, "pr-body-final.txt")
    with open(final_body_path, "w") as f:
        f.write(f"Resolves: {issue_url}\n\n{pr_body}")

    finalize_result = subprocess.run(
        [_find_script("finalize-epic-pr.sh"), repo, base_branch, epic_key,
         pr_title, final_body_path],
        capture_output=True, text=True
    )
    if finalize_result.returncode != 0:
        raise RuntimeError(
            f"finalize-epic-pr.sh failed: {finalize_result.stderr.strip()[-300:]}"
        )

    ready_line = finalize_result.stdout.strip()
    if ready_line:
        print(ready_line)


if __name__ == "__main__":
    main()
