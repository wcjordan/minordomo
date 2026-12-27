#!/usr/bin/env python3
"""Move epics still tracked in beads to GitHub issue tracking, then close their beads.

Each open Story bead is one epic. Its beads are translated to the issue's labels and checklist:

  no Stage beads, Plan bead in_progress or closed  state:plan-awaiting-review
  no Stage beads otherwise                         state:planning
  some Stage beads not closed                      state:implementing, plus the checklist
  all Stage beads closed                           state:awaiting-final-review, plus the checklist

The epic keeps its Story bead ID as its epic key, recorded in an "epic-key:<id>" label, because its
branches and spec doc are already named after it (see resolve-epic-key.sh).

Left in beads for now: epics with a Stage in progress, since a worker job is running it, and epics of
repos that are not in config.yaml.

Safe to re-run: the state label is written after everything else on the issue, so an issue that has one
only needs its beads closed. The Story bead is closed last, so an interrupted epic is picked up again.

Usage: shared/migrate-beads-epics.py
Prints one line per epic. Exits 1 if any epic could not be migrated; the others still are.
"""

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

SHARED = Path(__file__).resolve().parent


def run(*cmd):
    proc = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, timeout=120)
    if proc.returncode != 0:
        raise RuntimeError(f"{Path(str(cmd[0])).name} {' '.join(map(str, cmd[1:4]))} "
                           f"exited {proc.returncode}: {proc.stderr.strip()[:300]}")
    return proc.stdout


def stage_number(bead):
    match = re.match(r"Stage (\d+): ", bead.get("title", ""))
    return int(match.group(1)) if match else None


def epic_state(plans, stages):
    if stages:
        done = all(s["status"] == "closed" for s in stages)
        return "state:awaiting-final-review" if done else "state:implementing"
    # A closed plan with no stages should not happen; Majordomo Step 6 redoes the hand-over.
    if any(p["status"] in ("in_progress", "closed") for p in plans):
        return "state:plan-awaiting-review"
    return "state:planning"


def write_checklist(repo, number, stages):
    with tempfile.NamedTemporaryFile("w", suffix=".md") as spec:
        spec.writelines(f"## {s['title']}\n" for s in stages)
        spec.flush()
        run(SHARED / "gh-checklist.sh", "create", repo, number, spec.name)
    for n, stage in enumerate(stages, 1):
        if stage["status"] == "closed":
            run(SHARED / "gh-checklist.sh", "tick", repo, number, n)


def migrate(story, tracked_repos):
    """Migrate one epic and return a description of what was done."""
    match = re.search(r"https://github\.com/wcjordan/([^/\s]+)/issues/(\d+)", story.get("description") or "")
    if not match:
        raise RuntimeError("no GH issue URL in the Story bead")
    repo, number = match.groups()
    if repo not in tracked_repos:
        return f"skipped: {repo} is not in config.yaml"

    children = json.loads(run("bd", "list", "--parent", story["id"], "--all", "--json"))
    plans = [c for c in children if c.get("title", "").startswith("Plan:")]
    stages = sorted((c for c in children if stage_number(c)), key=stage_number)
    if any(s["status"] == "in_progress" for s in stages):
        return "skipped: a stage is in progress"
    if [stage_number(s) for s in stages] != list(range(1, len(stages) + 1)):
        raise RuntimeError("Stage beads are not numbered 1..N")

    issue = json.loads(run("gh", "api", f"/repos/wcjordan/{repo}/issues/{number}"))
    labels = {label["name"] for label in issue.get("labels", [])}
    if issue["state"] == "closed":
        result = f"{repo}#{number} is already closed"
    elif any(name.startswith("state:") for name in labels):
        result = f"{repo}#{number} was already migrated"
    else:
        state = epic_state(plans, stages)
        run(SHARED / "ensure-gh-labels.sh", repo)
        new_labels = [f"epic-key:{story['id']}", "pipeline-ingested"]
        if not labels & {"P0", "P1", "P2", "P3", "P4"}:
            new_labels.append(f"P{story.get('priority', 2)}")
        for label in new_labels:
            run(SHARED / "gh-state-label.sh", "set", repo, number, label)
        if stages:
            write_checklist(repo, number, stages)
        run(SHARED / "gh-state-label.sh", "set", repo, number, state)
        result = f"migrated to {repo}#{number} as {state}"

    for bead in [*children, story]:
        if bead.get("status") != "closed":
            run(SHARED / "beads-write.sh", "close", bead["id"])
    return result


def main():
    with open(SHARED / "config.yaml") as f:
        tracked_repos = {p["repo"] for p in yaml.safe_load(f)["projects"]}
    failed = False
    for story in json.loads(run(SHARED / "list-story-beads.sh")):
        try:
            print(f"{story['id']}: {migrate(story, tracked_repos)}")
        except Exception as e:
            failed = True
            print(f"{story['id']}: ERROR: {e}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
