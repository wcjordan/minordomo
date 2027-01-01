#!/usr/bin/env python3
"""Shared git and subprocess helpers for run-finalizer.py and launch-cloud-worker.py."""

import os
import shutil
import subprocess
from pathlib import Path

SHARED = Path(__file__).resolve().parent

CRED_PREFIXES = ("GH_TOKEN", "GH_APP", "JENKINS_API_KEY", "DISCORD_WEBHOOK_URL", "CLAUDE_ROUTINE_")


def find_script(name: str) -> str:
    """Resolve a script name via PATH first, then fall back to SHARED/name."""
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def filtered_env() -> dict:
    """Return a copy of os.environ with credential variables removed."""
    return {k: v for k, v in os.environ.items()
            if not any(k == p or k.startswith(p) for p in CRED_PREFIXES)}


def git(args: list, cwd: str, env: dict = None) -> subprocess.CompletedProcess:
    return subprocess.run(["git"] + args, capture_output=True, text=True,
                          cwd=cwd, env=env or os.environ.copy())


def git_check(args: list, cwd: str, env: dict = None) -> str:
    result = git(args, cwd, env)
    if result.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def git_identity_env() -> dict:
    """Build an env dict with git identity, inheriting os.environ."""
    env = os.environ.copy()
    root_domain = os.environ.get("ROOT_DOMAIN", "minordomo.local")
    git_email = f"{root_domain.split('.')[0]}@gmail.com"
    env["GIT_AUTHOR_NAME"] = "minordomo"
    env["GIT_COMMITTER_NAME"] = "minordomo"
    env["GIT_AUTHOR_EMAIL"] = git_email
    env["GIT_COMMITTER_EMAIL"] = git_email
    return env


def clone_repo(repo: str, clone_dir: str) -> None:
    """Clone repo wcjordan/<repo> to clone_dir. Raises RuntimeError on failure."""
    result = subprocess.run(
        ["gh", "repo", "clone", f"wcjordan/{repo}", clone_dir],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(f"gh repo clone failed: {result.stderr.strip()[-500:]}")
