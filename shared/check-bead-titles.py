#!/usr/bin/env python3
"""Check that unfinished beads have the titles the pipeline relies on. Run after Majordomo.

Jobs find beads by title prefix, so a misnamed bead is skipped or fails a later job. Reports:

  - a child of a Story that isn't titled "Plan: <title>" or "Stage N: <title>"
  - two Stage beads with the same number under one Story
  - an ingested GH issue (description starts "GH Issue:") with no parent and no "Story: " title

Closed beads are ignored, as are hand-filed beads outside a Story, which may have any title.

Output (stdout): a single-line JSON run log, readable by check-run-errors.py
Exits 1 if a title is wrong or the beads could not be read, 0 otherwise.
"""

import json
import re
import subprocess
import sys


def find_problems(tasks):
    problems = []
    by_id = {t["id"]: t for t in tasks}
    stage_ids = {}
    for task in tasks:
        title = task.get("title") or ""
        parent = by_id.get(task.get("parent")) or {}
        in_story = (parent.get("title") or "").startswith("Story:")
        is_open = task.get("status") != "closed"
        stage = re.match(r"Stage (\d+): \S", title)

        if in_story and stage:
            # A closed stage still holds its number.
            stage_ids.setdefault((parent["id"], int(stage.group(1))), []).append(task)
        elif in_story and is_open and not re.match(r"Plan: \S", title):
            problems.append(f"{task['id']}: {title!r} is under Story {parent['id']} but is not titled "
                            "'Stage N: <title>' or 'Plan: <title>'")
        elif (is_open and not task.get("parent") and not re.match(r"Story: \S", title)
              and (task.get("description") or "").startswith("GH Issue:")):
            problems.append(f"{task['id']}: {title!r} tracks a GH issue but is not titled 'Story: <title>'")

    for (story_id, number), stages in stage_ids.items():
        if len(stages) > 1 and any(t.get("status") != "closed" for t in stages):
            ids = ", ".join(sorted(t["id"] for t in stages))
            problems.append(f"{ids}: more than one Stage {number} under Story {story_id}")
    return problems


def main():
    try:
        proc = subprocess.run(["bd", "list", "--all", "--limit", "0", "--json"],
                              capture_output=True, text=True, timeout=120)
        if proc.returncode != 0:
            raise RuntimeError(proc.stderr.strip()[:300])
        errors = [f"incorrect bead title: {p}" for p in find_problems(json.loads(proc.stdout))]
    except Exception as e:
        errors = [f"could not check bead titles: {e}"]

    print(json.dumps({
        "status": "failure" if errors else "success",
        "steps": [{"step": "check_bead_titles", "status": "error" if errors else "ok"}],
        "errors": errors,
    }))
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
