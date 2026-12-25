#!/usr/bin/env python3
"""Create a Story's Stage beads from its spec doc, titled "Stage N: <title>" and chained in order.

The worker job finds stages by the "Stage N:" title prefix, so titles are built here rather than
by an agent. Each stage is made to depend on the one before it.

Safe to re-run after a failure: a stage that already has a bead is reused, not duplicated.

Usage: shared/create-stage-beads.py <story_bead_id> <spec_file> <priority>
Output (stdout): the Stage bead IDs, one per line in stage order
Exits 1 with a message on stderr if the spec's stages can't be parsed (nothing is created) or a
beads command fails (stages created so far are kept).
"""

import json
import re
import subprocess
import sys
from pathlib import Path

BEADS_WRITE = Path(__file__).resolve().parent / "beads-write.sh"


def parse_stages(spec):
    """Return the stage titles in order, requiring headings numbered 1..N."""
    titles = []
    fence = None
    for line in spec.splitlines():
        marker = re.match(r"\s*(```|~~~)", line)
        if marker:
            if fence is None:
                fence = marker.group(1)
            elif fence == marker.group(1):
                fence = None
            continue
        if fence or not re.match(r"##\s+Stage\b", line):
            continue
        heading = re.match(r"##\s+Stage\s+(\d+):\s*(\S.*?)\s*$", line)
        if not heading:
            raise ValueError(f"malformed stage heading (expected '## Stage N: <title>'): {line!r}")
        if int(heading.group(1)) != len(titles) + 1:
            raise ValueError(f"expected Stage {len(titles) + 1} but found: {line!r}")
        titles.append(heading.group(2))
    if not titles:
        raise ValueError("no '## Stage N: <title>' headings found")
    return titles


def run(*cmd):
    # stderr passes through to the build log.
    return subprocess.run([str(c) for c in cmd], stdout=subprocess.PIPE, text=True, check=True).stdout


def existing_stages(story_id):
    """Map stage number to bead ID for the Story's existing Stage beads."""
    stages = {}
    for task in json.loads(run("bd", "list", "--parent", story_id, "--all", "--limit", "0", "--json")):
        match = re.match(r"Stage (\d+):", task.get("title") or "")
        if match:
            stages[int(match.group(1))] = task["id"]
    return stages


def main():
    if len(sys.argv) != 4:
        sys.exit("Usage: create-stage-beads.py <story_bead_id> <spec_file> <priority>")
    story_id, spec_file, priority = sys.argv[1:]
    try:
        titles = parse_stages(Path(spec_file).read_text())
        existing = existing_stages(story_id)
        previous = None
        for number, title in enumerate(titles, start=1):
            bead_id = existing.get(number)
            if not bead_id:
                created = json.loads(run(BEADS_WRITE, "create", f"Stage {number}: {title}",
                                         "--parent", story_id, "--priority", priority, "--json"))
                bead_id = created["id"]
            if previous:
                run(BEADS_WRITE, "dep", "add", bead_id, previous)
            print(bead_id, flush=True)
            previous = bead_id
    except (OSError, ValueError, KeyError, TypeError, subprocess.CalledProcessError) as e:
        sys.exit(f"create-stage-beads: {story_id}: {e}")


if __name__ == "__main__":
    main()
