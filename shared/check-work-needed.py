#!/usr/bin/env python3
"""Decide whether Majordomo has anything to do, so Claude is only launched when it does.

Mirrors the condition under which each step of majordomo/system-prompt.md acts:

  Step 3   a GH issue has not been ingested yet
  Step 5   an open Plan bead can be launched
  Step 6   an in_progress Plan bead's PR has been merged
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


def plan_pr_merged(task):
    epic_key, _, repo = story_info(task["id"])
    proc = subprocess.run([str(SHARED / "check-pr-merged.sh"), repo, epic_key, task["id"]],
                          capture_output=True, text=True, timeout=120)
    # The script exits 1 both for "not merged" and when gh fails; only the latter writes to stderr.
    if proc.returncode != 0 and proc.stderr.strip():
        raise RuntimeError(f"check-pr-merged.sh {task['id']}: {proc.stderr.strip()[:300]}")
    return proc.returncode == 0


def check_issues(config):
    for project in config["projects"]:
        for issue in run_json(SHARED / "list-new-issues.sh", project["repo"])["issues"]:
            yield f"new issue {project['repo']}#{issue['number']}"


def check_planning_work(config):
    """Step 5: GH issues with state:planning label (primary) plus open beads Plan tasks (fallback)."""
    impl_tasks = run_json(SHARED / "list-impl-tasks-ready.sh")
    best_impl_priority = min((t.get("priority", 4) for t in impl_tasks), default=4)

    # Primary: GH issues with state:planning.
    seen_issue_numbers = set()
    for project in config["projects"]:
        repo = project["repo"]
        issues = run_json("gh", "api",
                          f"repos/wcjordan/{repo}/issues?labels=state:planning&state=open&per_page=100",
                          "--paginate")
        allowed = config.get("allowed_gh_users", [])
        for issue in issues:
            if issue.get("author", {}).get("login") not in allowed:
                continue
            num = issue["number"]
            seen_issue_numbers.add(num)
            if needs_input(repo, str(num)):
                continue
            priority = _extract_priority_from_labels(issue.get("labels", []))
            if best_impl_priority >= priority:
                yield f"GH issue {repo}#{num} is ready for planning"
                return

    # Fallback: beads Plan tasks not already covered by a GH entry.
    plans = [t for t in run_json(SHARED / "list-plan-beads.sh") if not awaiting_input(t)]
    for plan in plans:
        try:
            _, issue_number, repo = story_info(plan["id"])
        except Exception:
            continue
        if int(issue_number) in seen_issue_numbers:
            continue
        priority = plan.get("priority", 4)
        if best_impl_priority >= priority:
            yield f"plan {plan['id']} can be launched"
            return


def _extract_priority_from_labels(labels):
    """Extract integer priority (0-4) from a list of GH label dicts. Defaults to 2 (P2)."""
    for label in labels:
        name = label.get("name", "")
        if name in ("P0", "P1", "P2", "P3", "P4"):
            return int(name[1])
    return 2


def check_ready_tasks(_config):
    """Step 8: implementation tasks ready to launch."""
    impl_tasks = run_json(SHARED / "list-impl-tasks-ready.sh")
    for task in impl_tasks:
        if not awaiting_input(task) and not stage_children(task["parent"], "--status=in_progress"):
            yield f"stage {task['id']} can be launched"


def check_merged_plans(config):
    seen_issue_numbers = set()

    # Primary: GH issues with state:plan-awaiting-review whose planning PR is merged.
    for project in config["projects"]:
        repo = project["repo"]
        issues = run_json("gh", "api",
                          f"repos/wcjordan/{repo}/issues?labels=state:plan-awaiting-review&state=open&per_page=100",
                          "--paginate")
        for issue in issues:
            num = issue["number"]
            title = issue.get("title", "")
            seen_issue_numbers.add(num)
            epic_key = run(SHARED / "gh-epic-key.sh", repo, str(num), title).strip()
            merged = run_json("gh", "pr", "list",
                              "--repo", f"wcjordan/{repo}",
                              "--head", f"task/{epic_key}",
                              "--state", "merged",
                              "--json", "number")
            if merged:
                yield f"GH issue {repo}#{num} plan PR merged"
                return

    # Fallback: beads in-progress plan tasks not already covered by a GH entry.
    for task in run_json(SHARED / "list-plan-beads.sh", "--status=in_progress"):
        try:
            _, issue_number, _ = story_info(task["id"])
            if int(issue_number) in seen_issue_numbers:
                continue
        except Exception:
            pass
        if plan_pr_merged(task):
            yield f"plan PR for {task['id']} merged"
            return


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
