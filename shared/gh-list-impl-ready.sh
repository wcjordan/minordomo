#!/usr/bin/env bash
# List epics ready for implementation across all repos in config.yaml.
# Uses gh-list-epics.sh <repo> state:implementing, then excludes:
#   - Epics with needs_input
#   - Epics with stage-in-progress (already claimed)
#   - Epics with no unchecked stage (all done or empty checklist)
# Returns a JSON array of {epic_key, issue_number, repo, priority, start_stage_num, has_done_stages}
# sorted by: has_done_stages desc, priority asc, issue_number asc.
# An epic whose checklist cannot be read is reported on stderr and left out.
# Usage: gh-list-impl-ready.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

python3 -c "
import json, os, shutil, subprocess, sys
import yaml

script_dir = sys.argv[1]

def find_script(name):
    # Use PATH first (allows test mocking), fall back to SCRIPT_DIR.
    found = shutil.which(name)
    return found if found else os.path.join(script_dir, name)

with open(os.path.join(script_dir, 'config.yaml')) as f:
    config = yaml.safe_load(f)

results = []

for project in config.get('projects', []):
    repo = project['repo']
    try:
        epics_json = subprocess.run(
            [find_script('gh-list-epics.sh'), repo, 'state:implementing'],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=True).stdout
        epics = json.loads(epics_json)
    except (subprocess.CalledProcessError, json.JSONDecodeError) as e:
        print(f'gh-list-impl-ready: skipping {repo}: {e}', file=sys.stderr)
        continue

    for epic in epics:
        if epic.get('needs_input'):
            continue

        # Skip if already claimed (stage-in-progress label)
        claimed = subprocess.run(
            [find_script('gh-claim-stage.sh'), 'is-claimed', repo, str(epic['number'])],
            capture_output=True, text=True)
        if claimed.returncode == 0:
            continue

        # Get first unchecked stage number
        fu = subprocess.run(
            [find_script('gh-checklist.sh'), 'first-unchecked', repo, str(epic['number'])],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if fu.returncode != 0:
            print(f'gh-list-impl-ready: skipping {repo}#{epic[\"number\"]}: checklist read failed: {fu.stderr.strip()}', file=sys.stderr)
            continue
        start_str = fu.stdout.strip()
        if not start_str:
            continue  # all stages done
        try:
            start_stage_num = int(start_str)
        except ValueError:
            print(f'gh-list-impl-ready: skipping {repo}#{epic[\"number\"]}: unexpected first-unchecked output: {start_str!r}', file=sys.stderr)
            continue

        results.append({
            'epic_key': epic['epic_key'],
            'issue_number': epic['number'],
            'repo': repo,
            'priority': epic['priority'],
            'start_stage_num': start_stage_num,
            'has_done_stages': start_stage_num > 1,
        })

# has_done_stages desc, priority asc, issue_number asc
results.sort(key=lambda e: (not e['has_done_stages'], e['priority'], e['issue_number']))
print(json.dumps(results))
" "$SCRIPT_DIR"
