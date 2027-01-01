#!/usr/bin/env python3
"""Handle a failed claude exit in a worker job.

Usage: handle-worker-exit.py [--manual] <report_file> <exit_code> [<claude_output_file>]

Run from the target repo checkout with REPO, GH_ISSUE_NUMBER, EPIC_KEY, STAGE_NUM, FEATURE_BRANCH.
Always exits 0 so that a failure here cannot hide the original worker failure.

Steps:
  1. Save partial work (push-partial-work.sh).
  2. --manual: skip to step 6 (no GitHub calls).
  3. Check for needs-input label; if set, skip to step 6.
  4. Read recent comments (24 h) and look for an earlier failure of the same stage.
     Then post this failure's comment.
  5. Release the stage claim if no recent prior failure and the comment posted.
  6. Append the structured error to the report (write-worker-exit-error.sh).
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

SHARED = Path(__file__).resolve().parent
WORKER_EXIT_MARKER_PREFIX = "<!-- minordomo-worker-exit: "
WORKER_EXIT_MARKER_SUFFIX = " -->"
WORKER_BOT = "jenkins-flipperkid[bot]"

NEXT_RELEASED = "retried on the next Majordomo run"
NEXT_KEPT = "the sweep releases the claim after 12 hours"
NEXT_NEEDS_INPUT = "a person removes the needs-input label"
NEXT_MANUAL = "no retry; this was a manual run"


def _find_script(name):
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def push_partial(exit_code):
    """Return (branch_or_skipped, error_note)."""
    script = _find_script("push-partial-work.sh")
    result = subprocess.run([script, "claude exited " + exit_code],
                            text=True, capture_output=True)
    if result.returncode != 0:
        return "", "push-partial-work.sh failed: " + result.stderr.strip()[:200]
    return result.stdout.strip(), ""


def get_labels(repo, issue):
    result = subprocess.run(
        ["gh", "api", "/repos/wcjordan/" + repo + "/issues/" + issue + "/labels"],
        text=True, capture_output=True)
    if result.returncode != 0:
        raise RuntimeError("labels fetch failed: " + result.stderr.strip()[:200])
    return json.loads(result.stdout)


def has_needs_input(labels):
    return any(lbl.get("name") == "needs-input" for lbl in labels)


def _since_iso(hours):
    dt = datetime.now(timezone.utc) - timedelta(hours=hours)
    return dt.strftime("%Y-%m-%dT%H:%M:%SZ")


def get_recent_comments(repo, issue):
    since = _since_iso(24)
    result = subprocess.run(
        ["gh", "api", "--paginate",
         "/repos/wcjordan/" + repo + "/issues/" + issue + "/comments?since=" + since + "&per_page=100"],
        text=True, capture_output=True,
    )
    if result.returncode != 0:
        raise RuntimeError("comments fetch failed: " + result.stderr.strip()[:200])
    raw = result.stdout.strip()
    if not raw:
        return []
    comments = []
    for line in raw.splitlines():
        line = line.strip()
        if not line:
            continue
        parsed = json.loads(line)
        if isinstance(parsed, list):
            comments.extend(parsed)
        elif isinstance(parsed, dict):
            comments.append(parsed)
    return comments


def _parse_marker(body):
    prefix = WORKER_EXIT_MARKER_PREFIX
    suffix = WORKER_EXIT_MARKER_SUFFIX
    idx = body.rfind(prefix)
    if idx == -1:
        return {}
    end = body.find(suffix, idx + len(prefix))
    if end == -1:
        return {}
    try:
        return json.loads(body[idx + len(prefix):end])
    except json.JSONDecodeError:
        return {}


def earlier_failure_exists(comments, epic_key, stage_num):
    """Return True if a bot comment in the last 24 h records a failure of this epic+stage."""
    cutoff = datetime.now(timezone.utc) - timedelta(hours=24)
    for c in comments:
        user = c.get("user") or {}
        if user.get("login") != WORKER_BOT:
            continue
        created_at = c.get("created_at", "")
        try:
            ts = datetime.strptime(created_at, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        except ValueError:
            continue
        if ts < cutoff:
            continue
        marker = _parse_marker(c.get("body", ""))
        if marker.get("epic_key") == epic_key and str(marker.get("stage")) == str(stage_num):
            return True
    return False


def build_comment_body(exit_code, partial_branch, push_error, next_text, build_url):
    stage = os.environ.get("STAGE_NUM", "?")
    lines = ["Worker exited " + exit_code + " on stage " + stage + "."]

    if push_error:
        lines.append("Partial work: saving failed - " + push_error)
    elif partial_branch == "skipped":
        lines.append("Partial work: nothing to save (working tree was clean).")
    else:
        lines.append("Partial work saved to branch `" + partial_branch + "`.")

    if build_url:
        lines.append("Build: " + build_url)

    lines.append("Next: " + next_text + ".")

    marker_data = {
        "epic_key": os.environ.get("EPIC_KEY", ""),
        "stage": _safe_int(os.environ.get("STAGE_NUM", "0")),
    }
    lines.append(
        WORKER_EXIT_MARKER_PREFIX
        + json.dumps(marker_data, separators=(",", ": "))
        + WORKER_EXIT_MARKER_SUFFIX
    )
    return chr(10).join(lines)


def _safe_int(s):
    try:
        return int(s)
    except (ValueError, TypeError):
        return 0


def post_comment(repo, issue, body):
    result = subprocess.run(
        ["gh", "api", "--method", "POST",
         "/repos/wcjordan/" + repo + "/issues/" + issue + "/comments",
         "-f", "body=" + body],
        text=True, capture_output=True,
    )
    return result.returncode == 0


def release_claim(repo, issue):
    """Return empty string on success, error description on failure."""
    script = _find_script("gh-state-label.sh")
    result = subprocess.run([script, "remove", repo, issue, "stage-in-progress"],
                            text=True, capture_output=True)
    if result.returncode != 0:
        return "gh-state-label.sh remove failed: " + result.stderr.strip()[:200]
    return ""


def write_report(report_file, exit_code, claude_output, next_text, partial_branch):
    script = _find_script("write-worker-exit-error.sh")
    env = os.environ.copy()
    env["WORKER_EXIT_NEXT"] = next_text
    cmd = [script, report_file, exit_code]
    if claude_output:
        cmd.append(claude_output)
    subprocess.run(cmd, env=env)
    if partial_branch and partial_branch != "skipped":
        print("Partial work branch: " + partial_branch, flush=True)


def main():
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--manual", action="store_true")
    parser.add_argument("report_file")
    parser.add_argument("exit_code")
    parser.add_argument("claude_output", nargs="?", default="")
    args = parser.parse_args()

    repo = os.environ.get("REPO", "")
    issue = os.environ.get("GH_ISSUE_NUMBER", "")
    epic_key = os.environ.get("EPIC_KEY", "")
    stage_num = os.environ.get("STAGE_NUM", "")
    build_url = os.environ.get("BUILD_URL", "")

    partial_branch, push_error = push_partial(args.exit_code)
    if push_error:
        print("WARNING: " + push_error, file=sys.stderr, flush=True)

    next_text = NEXT_KEPT

    if args.manual:
        next_text = NEXT_MANUAL  # skip GitHub calls; go straight to step 6
    else:
        try:
            labels = get_labels(repo, issue)
            if has_needs_input(labels):
                next_text = NEXT_NEEDS_INPUT
                write_report(args.report_file, args.exit_code, args.claude_output,
                             next_text, partial_branch)
                return

            try:
                comments = get_recent_comments(repo, issue)
                prior_failure = earlier_failure_exists(comments, epic_key, stage_num)
            except RuntimeError as e:
                print("WARNING: " + str(e), file=sys.stderr, flush=True)
                prior_failure = True  # cannot read: keep claim

            comment_next = next_text if prior_failure else NEXT_RELEASED
            comment_body = build_comment_body(
                args.exit_code, partial_branch, push_error,
                comment_next,
                build_url,
            )
            comment_ok = post_comment(repo, issue, comment_body)

            if not prior_failure and comment_ok:
                release_err = release_claim(repo, issue)
                if release_err:
                    print("WARNING: " + release_err, file=sys.stderr, flush=True)
                    next_text = NEXT_KEPT + " (claim release failed)"
                else:
                    next_text = NEXT_RELEASED
            # else: prior failure or comment failed - keep claim

        except Exception as e:
            print("WARNING: GitHub error: " + str(e), file=sys.stderr, flush=True)

    write_report(args.report_file, args.exit_code, args.claude_output,
                 next_text, partial_branch)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        print("ERROR in handle-worker-exit.py: " + str(e), file=sys.stderr, flush=True)
    sys.exit(0)
