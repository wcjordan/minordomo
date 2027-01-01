#!/usr/bin/env python3
"""Worker session management for Claude Code cloud workers.

Module and CLI for tracking cloud worker sessions via GitHub issue comments.

CLI usage:
  worker_session.py owns-claim <repo> <issue_number>

Exit codes:
  0 - claim belongs to a cloud session
  1 - claim belongs to Jenkins (or no cloud record found)
  2 - GitHub could not be read
"""

import json
import subprocess
import sys

BOT_LOGIN = "jenkins-flipperkid[bot]"
RECORD_PREFIX = "<!-- minordomo-worker-session:"
RECORD_SUFFIX = "-->"


def build_branch_name(epic_key: str) -> str:
    """Build a work branch name: claude/<epic_key>-<UTC yyyymmddHHMMSS>."""
    from datetime import datetime, timezone
    ts = datetime.now(timezone.utc).strftime("%Y%m%d%H%M%S")
    return f"claude/{epic_key}-{ts}"


def build_comment_body(epic_key: str, branch: str, start_stage: int,
                       session_url: str = "") -> str:
    """Build the session record comment body."""
    record = {
        "epic_key": epic_key,
        "branch": branch,
        "start_stage": start_stage,
        "session_url": session_url,
        "status": "started",
    }
    return (
        f"Cloud worker session started for `{epic_key}` from stage {start_stage}.\n\n"
        f"{RECORD_PREFIX} {json.dumps(record)} {RECORD_SUFFIX}"
    )


def parse_record(comment: dict) -> dict | None:
    """Parse a worker session record from a REST comment dict.

    Only comments by BOT_LOGIN are considered. Malformed or missing lines return None.
    """
    user_login = (comment.get("user") or {}).get("login", "")
    if user_login != BOT_LOGIN:
        return None

    body = comment.get("body", "")
    for line in body.splitlines():
        line = line.strip()
        if not line.startswith(RECORD_PREFIX):
            continue
        if not line.endswith(RECORD_SUFFIX):
            continue
        inner = line[len(RECORD_PREFIX):-len(RECORD_SUFFIX)].strip()
        try:
            record = json.loads(inner)
        except json.JSONDecodeError:
            continue
        if not isinstance(record, dict):
            continue
        required = ("epic_key", "branch", "status")
        if not all(k in record for k in required):
            continue
        record["_comment_created_at"] = comment.get("created_at", "")
        record["_comment_id"] = comment.get("id")
        return record
    return None


def _fetch_paginated(url: str) -> list:
    """Fetch a paginated gh api endpoint. Raises RuntimeError on failure."""
    proc = subprocess.run(
        ["gh", "api", "--paginate", url],
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"gh api {url} exited {proc.returncode}: {proc.stderr.strip()[-300:]}"
        )
    raw = proc.stdout.strip()
    if not raw:
        return []
    # --paginate may concatenate multiple JSON arrays; merge them all
    results = []
    decoder = json.JSONDecoder()
    idx = 0
    while idx < len(raw):
        while idx < len(raw) and raw[idx].isspace():
            idx += 1
        if idx >= len(raw):
            break
        obj, end = decoder.raw_decode(raw, idx)
        if isinstance(obj, list):
            results.extend(obj)
        idx = end
    return results


def current_record(repo: str, issue_number: int) -> dict | None:
    """Find the current session record: newest non-failed record by the bot.

    Raises RuntimeError if GitHub could not be read. Returns None if no records.
    """
    comments = _fetch_paginated(f"/repos/wcjordan/{repo}/issues/{issue_number}/comments")
    records = []
    for comment in comments:
        record = parse_record(comment)
        if record is None:
            continue
        if record.get("status") == "failed":
            continue
        records.append(record)

    if not records:
        return None

    records.sort(key=lambda r: r.get("_comment_created_at", ""))
    return records[-1]


def _latest_stage_in_progress_time(repo: str, issue_number: int) -> str | None:
    """Get the latest time stage-in-progress was labeled. Raises on failure."""
    timeline = _fetch_paginated(f"/repos/wcjordan/{repo}/issues/{issue_number}/timeline")
    latest = None
    for event in timeline:
        if event.get("event") != "labeled":
            continue
        if (event.get("label") or {}).get("name") != "stage-in-progress":
            continue
        created_at = event.get("created_at", "")
        if created_at and (latest is None or created_at > latest):
            latest = created_at
    return latest


def claim_owner(repo: str, issue_number: int) -> str:
    """Determine whether the current stage-in-progress claim belongs to a cloud session.

    Returns "cloud" if a cloud session owns the claim, "jenkins" otherwise.
    Raises RuntimeError if GitHub could not be read.
    """
    record = current_record(repo, issue_number)
    if record is None:
        return "jenkins"

    latest_claim_time = _latest_stage_in_progress_time(repo, issue_number)
    if latest_claim_time is None:
        return "jenkins"

    record_created_at = record.get("_comment_created_at", "")
    # Cloud owns the claim if the record was created at or after the claim was added
    if record_created_at >= latest_claim_time:
        return "cloud"
    return "jenkins"


def needs_input_timeline(repo: str, issue_number: int) -> tuple:
    """Get needs-input label status and timeline events.

    Returns (is_currently_set, last_added_at, last_removed_at).
    is_currently_set: bool — whether needs-input is on the issue right now.
    last_added_at: str|None — ISO timestamp of the most recent labeled event.
    last_removed_at: str|None — ISO timestamp of the most recent unlabeled event.
    Raises RuntimeError if GitHub could not be read.
    """
    labels = _fetch_paginated(f"/repos/wcjordan/{repo}/issues/{issue_number}/labels")
    is_set = any(lbl.get("name") == "needs-input" for lbl in labels)

    timeline = _fetch_paginated(f"/repos/wcjordan/{repo}/issues/{issue_number}/timeline")
    last_added_at = None
    last_removed_at = None
    for event in timeline:
        if (event.get("label") or {}).get("name") != "needs-input":
            continue
        created_at = event.get("created_at", "")
        if event.get("event") == "labeled":
            if last_added_at is None or created_at > last_added_at:
                last_added_at = created_at
        elif event.get("event") == "unlabeled":
            if last_removed_at is None or created_at > last_removed_at:
                last_removed_at = created_at

    return is_set, last_added_at, last_removed_at


def all_session_records(repo: str, issue_number: int) -> list:
    """Get all session records including failed ones, sorted by created_at.

    Raises RuntimeError if GitHub could not be read.
    """
    comments = _fetch_paginated(f"/repos/wcjordan/{repo}/issues/{issue_number}/comments")
    records = []
    for comment in comments:
        record = parse_record(comment)
        if record is None:
            continue
        records.append(record)
    records.sort(key=lambda r: r.get("_comment_created_at", ""))
    return records


def main():
    args = sys.argv[1:]
    if len(args) < 3 or args[0] != "owns-claim":
        print("Usage: worker_session.py owns-claim <repo> <issue_number>", file=sys.stderr)
        sys.exit(2)

    repo = args[1]
    try:
        issue_number = int(args[2])
    except ValueError:
        print("worker_session.py: issue_number must be an integer", file=sys.stderr)
        sys.exit(2)

    try:
        owner = claim_owner(repo, issue_number)
    except RuntimeError as e:
        print(f"worker_session.py: {e}", file=sys.stderr)
        sys.exit(2)

    sys.exit(0 if owner == "cloud" else 1)


if __name__ == "__main__":
    main()
