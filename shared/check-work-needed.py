#!/usr/bin/env python3
"""Decide whether Majordomo has anything to do, so Claude is only launched when it does.

Mirrors the condition under which each step of majordomo/system-prompt.md acts:

  Step 3   a GH issue has not been ingested yet
  Step 5   a state:planning issue can be launched
  Step 6   a state:plan-awaiting-review issue's plan PR has been merged
  Step 8   an implementation task can be launched
  Step 9   a Story's stages are all closed and its PR is missing or not finalized
  Step 10  a Story's stages are all closed and its PR has been merged

Keep this in sync when adding or changing a Majordomo step.

Exits 0 (proceed) if any condition holds, or if anything could not be checked (fail-open, so that
Claude runs and reports the problem). Exits 1 (skip) if there is nothing to do.
Writes a JSON object to stdout on both paths.
"""

import json
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

import yaml

SHARED = Path(__file__).resolve().parent


def run(*cmd):
    """Run a command and return its stdout, raising if it fails."""
    proc = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=120)
    if proc.returncode != 0:
        raise RuntimeError(f"{Path(str(cmd[0])).name} {' '.join(map(str, cmd[1:]))} "
                           f"exited {proc.returncode}: {proc.stderr.strip()[:300]}")
    return proc.stdout


def run_json(*cmd):
    return json.loads(run(*cmd))


@lru_cache(maxsize=None)
def story_info(task_id):
    """Return (epic_key, issue_number, repo) for a bead."""
    epic_key, issue_number, repo = run(SHARED / "get-story-key.sh", task_id).split()
    return epic_key, issue_number, repo


@lru_cache(maxsize=None)
def needs_input(repo, issue_number):
    issue = run_json("gh", "issue", "view", issue_number, "--repo", f"wcjordan/{repo}", "--json", "labels")
    return any(label.get("name") == "needs-input" for label in issue.get("labels", []))


def awaiting_input(task):
    _, issue_number, repo = story_info(task["id"])
    return needs_input(repo, issue_number)


def stage_children(story_id, *flags):
    children = run_json("bd", "list", "--parent", story_id, *flags, "--json")
    return [t for t in children if t.get("title", "").startswith("Stage")]


def check_issues(config):
    for project in config["projects"]:
        for issue in run_json(SHARED / "list-new-issues.sh", project["repo"])["issues"]:
            yield f"new issue {project['repo']}#{issue['number']}"


def epics_with_label(config, label):
    """Yield (repo, epic) for each open epic carrying a pipeline label."""
    for project in config["projects"]:
        for epic in run_json(SHARED / "gh-list-epics.sh", project["repo"], label):
            yield project["repo"], epic


def check_planning_work(config):
    # Stage 7 of the GitHub issues migration switches this guard from beads to GH issues.
    impl_tasks = run_json(SHARED / "list-impl-tasks-ready.sh")
    best_impl_priority = min((t.get("priority", 4) for t in impl_tasks), default=4)
    for repo, epic in epics_with_label(config, "state:planning"):
        if not epic["needs_input"] and best_impl_priority >= epic["priority"]:
            yield f"{repo}#{epic['number']} is ready for planning"


def check_ready_tasks(_config):
    """Step 8: implementation tasks ready to launch."""
    impl_tasks = run_json(SHARED / "list-impl-tasks-ready.sh")
    for task in impl_tasks:
        if not awaiting_input(task) and not stage_children(task["parent"], "--status=in_progress"):
            yield f"stage {task['id']} can be launched"


def check_merged_plans(config):
    for repo, epic in epics_with_label(config, "state:plan-awaiting-review"):
        if run(SHARED / "plan-pr-state.sh", repo, epic["epic_key"]).strip() == "merged":
            yield f"plan PR for {repo}#{epic['number']} merged"


def check_stories(config):
    base_branch = config.get("base_branch", "main")
    for story in run_json(SHARED / "list-story-beads.sh"):
        stages = stage_children(story["id"], "--all")
        if not stages or any(t.get("status") != "closed" for t in stages):
            continue
        epic_key, _, repo = story_info(story["id"])
        state = run_json(SHARED / "epic-pr-state.sh", repo, base_branch, epic_key)["state"]
        if state in ("none", "in_progress"):
            yield f"story {story['id']} is complete and its PR needs finalizing"
        elif state == "merged":
            yield f"story {story['id']} has a merged PR"


def main():
    reasons, warnings = [], []
    try:
        with open(SHARED / "config.yaml") as f:
            config = yaml.safe_load(f)
        for check in (check_issues, check_planning_work, check_ready_tasks, check_merged_plans, check_stories):
            try:
                reasons.extend(check(config))
            except Exception as e:
                warnings.append(f"{check.__name__}: {e}")
    except Exception as e:
        warnings.append(f"config: {e}")

    proceed = bool(reasons or warnings)
    result = {"step": "work_check", "status": "ok", "action": "proceed" if proceed else "exit"}
    if not proceed:
        result["reason"] = "no_work"
    if reasons:
        result["reasons"] = reasons
    if warnings:
        result["warnings"] = warnings
    print(json.dumps(result))
    sys.exit(0 if proceed else 1)


if __name__ == "__main__":
    main()
