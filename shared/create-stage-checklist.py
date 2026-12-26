#!/usr/bin/env python3
"""Create the Implementation Stages checklist in a GH issue body from a spec doc.

Strictly validates the spec's Stage headings (sequential numbering, no malformed headings),
then delegates to gh-checklist.sh create. Idempotent: a second run is a no-op.

Usage: shared/create-stage-checklist.py <repo> <issue-number> <spec-file>
Exits non-zero on parse error or gh-checklist.sh failure.
"""

import re
import subprocess
import sys
from pathlib import Path


def parse_stages(spec):
    """Return stage titles in order, requiring headings numbered 1..N."""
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


def main():
    if len(sys.argv) != 4:
        sys.exit("Usage: create-stage-checklist.py <repo> <issue-number> <spec-file>")
    repo, issue_number, spec_file = sys.argv[1:]
    spec_path = Path(spec_file)
    if not spec_path.exists():
        sys.exit(f"create-stage-checklist: spec file not found: {spec_file}")
    try:
        parse_stages(spec_path.read_text())
    except ValueError as e:
        sys.exit(f"create-stage-checklist: {e}")

    gh_checklist = Path(__file__).resolve().parent / "gh-checklist.sh"
    result = subprocess.run([str(gh_checklist), "create", repo, issue_number, spec_file])
    sys.exit(result.returncode)


if __name__ == "__main__":
    main()
