#!/usr/bin/env python3
"""Majordomo: automated development pipeline orchestration script.

Usage: majordomo.py [--dry-run] [--log-file <path>] [--config <path>]

Runs the ingestion and planning steps in order, writing the run log to stdout
and optionally to a file. Exits 1 if any step reports an error.

In dry-run mode, sets MAJORDOMO_DRY_RUN=1 for all shared scripts, so writes
are skipped. No trigger is called. Each step lists actions it would take.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

import yaml

SHARED = Path(__file__).resolve().parent


def _find_script(name: str) -> str:
    found = shutil.which(name)
    return found if found else str(SHARED / name)


def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def run_script(cmd: list, dry_run: bool = False, timeout: int = 120) -> tuple[str, str]:
    """Run a shared script, raising on non-zero exit or timeout. Returns (stdout, stderr)."""
    env = os.environ.copy()
    if dry_run:
        env["MAJORDOMO_DRY_RUN"] = "1"
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, env=env
        )
    except subprocess.TimeoutExpired as e:
        stderr = (e.stderr or b"").decode(errors="replace")
        raise RuntimeError(
            f"{Path(cmd[0]).name} timed out after {timeout}s: {stderr[-500:]}"
        ) from e
    if proc.returncode != 0:
        raise RuntimeError(
            f"{Path(cmd[0]).name} exited {proc.returncode}: "
            f"{proc.stderr.strip()[-500:]}"
        )
    return proc.stdout, proc.stderr


def run_check(cmd: list, dry_run: bool = False, timeout: int = 120) -> tuple[int, str, str, bool]:
    """Run a check script. Returns (returncode, stdout, stderr, timed_out)."""
    env = os.environ.copy()
    if dry_run:
        env["MAJORDOMO_DRY_RUN"] = "1"
    timed_out = False
    try:
        proc = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, env=env
        )
        return proc.returncode, proc.stdout, proc.stderr, False
    except subprocess.TimeoutExpired as e:
        stderr = (e.stderr or b"").decode(errors="replace")
        return 1, "", stderr, True


def _make_error(step: str, kind: str, message: str, next_action: str,
                repo: str = None, issue: int = None) -> dict:
    err = {"step": step, "kind": kind, "message": message, "next": next_action}
    if repo is not None:
        err["repo"] = repo
    if issue is not None:
        err["issue"] = issue
    return err


def _write_log_file(log_file: str, run_log: dict) -> None:
    if not log_file:
        return
    tmp = log_file + ".tmp"
    try:
        with open(tmp, "w") as f:
            json.dump(run_log, f)
            f.write("\n")
        os.replace(tmp, log_file)
    except OSError:
        pass


def step_load_config(config_path: str) -> tuple[dict | None, dict, list]:
    """Load and validate config.yaml. Returns (config, log_entry, errors)."""
    try:
        with open(config_path) as f:
            config = yaml.safe_load(f)
    except Exception as e:
        entry = {"step": "load_config", "status": "error", "message": str(e)}
        err = _make_error("load_config", "config_load_failed", str(e),
                          "fix config.yaml and retry")
        return None, entry, [err]

    problems = []
    users = config.get("allowed_gh_users")
    if not (isinstance(users, list) and users and all(isinstance(u, str) for u in users)):
        problems.append("allowed_gh_users must be a non-empty list of strings")
    projects = config.get("projects")
    if not (isinstance(projects, list) and projects
            and all(isinstance(p, dict) and "repo" in p for p in projects)):
        problems.append("projects must be a non-empty list with repo fields")

    if problems:
        msg = "; ".join(problems)
        entry = {"step": "load_config", "status": "error", "message": msg}
        err = _make_error("load_config", "config_invalid", msg,
                          "fix config.yaml and retry")
        return None, entry, [err]

    entry = {
        "step": "load_config",
        "status": "ok",
        "message": f"loaded {len(users)} user(s), {len(projects)} project(s)",
        "allowed_user_count": len(users),
        "projects": [{"repo": p["repo"]} for p in projects],
    }
    return config, entry, []


def step_schedule_check(dry_run: bool) -> tuple[str, dict, list]:
    """Run check-schedule.py. Returns (action, log_entry, errors)."""
    cmd = [_find_script("check-schedule.py")]
    rc, stdout, stderr, timed_out = run_check(cmd, dry_run=dry_run)
    try:
        data = json.loads(stdout)
        action = data.get("action", "")
        if action == "exit":
            return "exit", data, []
        if action == "proceed":
            return "proceed", data, []
        # Non-"exit"/"proceed" action from a non-zero exit is a crash
        if rc != 0:
            raise ValueError(f"unexpected action {action!r}")
        return "proceed", data, []
    except (json.JSONDecodeError, ValueError) as e:
        msg = (f"check-schedule.py {'timed out' if timed_out else f'exited {rc}'}: "
               f"{stderr.strip()[-300:] or stdout.strip()[-300:]}: parse error: {e}")
        err = _make_error("schedule_check", "schedule_check_failed", msg,
                          "retried on the next run")
        entry = {"step": "schedule_check", "status": "error", "message": msg}
        return "error", entry, [err]


def step_usage_check(dry_run: bool) -> tuple[str, dict, list]:
    """Run check-usage.py. Returns (action, log_entry, errors)."""
    cmd = [_find_script("check-usage.py")]
    rc, stdout, stderr, timed_out = run_check(cmd, dry_run=dry_run)
    try:
        data = json.loads(stdout)
        action = data.get("action", "")
        if action == "exit":
            return "exit", data, []
        if action == "proceed":
            return "proceed", data, []
        if rc != 0:
            raise ValueError(f"unexpected action {action!r}")
        return "proceed", data, []
    except (json.JSONDecodeError, ValueError) as e:
        msg = (f"check-usage.py {'timed out' if timed_out else f'exited {rc}'}: "
               f"{stderr.strip()[-300:] or stdout.strip()[-300:]}: parse error: {e}")
        err = _make_error("usage_check", "usage_check_failed", msg,
                          "retried on the next run")
        entry = {"step": "usage_check", "status": "error", "message": msg}
        return "error", entry, [err]


def step_requeue_and_advance(dry_run: bool) -> tuple[list, list]:
    """Run requeue-planning.sh and advance-finished-epics.sh. Returns (log_entries, errors)."""
    entries = []
    errors = []
    for script_name, step_name in [
        ("requeue-planning.sh", "requeue_planning"),
        ("advance-finished-epics.sh", "advance_finished_epics"),
    ]:
        cmd = [_find_script(script_name)]
        rc, stdout, stderr, timed_out = run_check(cmd, dry_run=dry_run)
        combined = (stdout + stderr).strip()
        if combined:
            print(combined)
        if rc != 0 or timed_out:
            msg = (f"{script_name} {'timed out' if timed_out else f'exited {rc}'}: "
                   f"{stderr.strip()[-300:]}")
            entries.append({"step": step_name, "status": "error", "message": msg})
            errors.append(_make_error(step_name, "shared_script_failed", msg,
                                      "retried on the next run"))
        else:
            entries.append({"step": step_name, "status": "ok"})
    return entries, errors


def step_poll_gh_issues(config: dict, dry_run: bool) -> tuple[dict, list]:
    """Ingest new issues. Returns (log_entry, errors)."""
    errors = []
    issues_processed = 0

    for project in config["projects"]:
        repo = project["repo"]
        cmd = [_find_script("list-new-issues.sh"), repo]
        try:
            stdout, _ = run_script(cmd, dry_run=dry_run)
        except RuntimeError as e:
            msg = str(e)
            errors.append(_make_error("poll_gh_issues", "list_new_issues_failed", msg,
                                      "retried on the next run", repo=repo))
            continue

        try:
            data = json.loads(stdout)
        except json.JSONDecodeError as e:
            msg = f"list-new-issues.sh output parse error for {repo}: {e}"
            errors.append(_make_error("poll_gh_issues", "list_new_issues_failed", msg,
                                      "retried on the next run", repo=repo))
            continue

        for issue in data.get("issues", []):
            number = issue["number"]
            labels = {lb.get("name") for lb in issue.get("labels", [])}
            priority_labels = [f"P{n}" for n in range(5) if f"P{n}" in labels]
            has_priority = bool(priority_labels)

            # Determine which labels to set in one request
            labels_to_set = ["pipeline-ingested", "state:planning"]
            if not has_priority:
                labels_to_set.append("P2")

            if dry_run:
                print(f"[dry-run] would set labels {labels_to_set} on {repo}#{number}")
                issues_processed += 1
                continue

            cmd_set = ([_find_script("gh-state-label.sh"), "set", repo, str(number)]
                       + labels_to_set)
            try:
                run_script(cmd_set, dry_run=False)
                issues_processed += 1
            except RuntimeError as e:
                msg = str(e)
                errors.append(_make_error("poll_gh_issues", "gh_label_failed", msg,
                                          "retried on the next run", repo=repo, issue=number))

    entry = {
        "step": "poll_gh_issues",
        "status": "ok" if not errors else "error",
        "issues_processed": issues_processed,
    }
    return entry, errors


def step_eval_planning_tasks(config: dict, dry_run: bool,
                             seen_impl_warnings: set) -> tuple[dict, list, bool]:
    """Launch at most one planner. Returns (log_entry, errors, planning_agent_launched)."""
    errors = []
    planning_agent_launched = False

    # Collect planning issues across all repos
    candidates = []
    for project in config["projects"]:
        repo = project["repo"]
        cmd = [_find_script("gh-list-epics.sh"), repo, "state:planning"]
        try:
            stdout, _ = run_script(cmd, dry_run=False)
            epics = json.loads(stdout)
        except (RuntimeError, json.JSONDecodeError) as e:
            errors.append(_make_error("eval_planning_tasks", "list_epics_failed", str(e),
                                      "retried on the next run", repo=repo))
            continue
        for epic in epics:
            if epic.get("needs_input"):
                continue
            candidates.append({**epic, "repo": repo})

    if not candidates:
        entry = {
            "step": "eval_planning_tasks",
            "status": "ok",
            "planning_agent_launched": False,
            "message": "no eligible planning tasks",
        }
        return entry, errors, False

    # Pick highest-priority candidate
    best = min(candidates, key=lambda e: (e["priority"], e["number"]))

    # Priority guard: check impl-ready epics
    cmd_impl = [_find_script("gh-list-impl-ready.sh")]
    rc, stdout, stderr, timed_out = run_check(cmd_impl, dry_run=False)

    # Collect stderr warnings
    for line in stderr.splitlines():
        if line.startswith("gh-list-impl-ready:") and line not in seen_impl_warnings:
            seen_impl_warnings.add(line)
            errors.append(_make_error("eval_planning_tasks", "list_impl_ready_failed",
                                      line, "retried on the next run"))

    if rc != 0 or timed_out:
        msg = (f"gh-list-impl-ready.sh {'timed out' if timed_out else f'exited {rc}'}: "
               f"{stderr.strip()[-300:]}")
        errors.append(_make_error("eval_planning_tasks", "list_impl_ready_failed", msg,
                                  "retried on the next run"))
        entry = {
            "step": "eval_planning_tasks",
            "status": "ok" if not errors else "error",
            "planning_agent_launched": False,
        }
        return entry, errors, False

    try:
        impl_epics = json.loads(stdout)
    except json.JSONDecodeError:
        impl_epics = []

    best_impl_priority = min((e.get("priority", 4) for e in impl_epics), default=4)
    planning_priority = best["priority"]

    if best_impl_priority < planning_priority:
        entry = {
            "step": "eval_planning_tasks",
            "status": "ok",
            "planning_agent_launched": False,
            "decision": "skip_planning_agent",
            "reason": "higher_priority_impl_work_available",
            "planning_priority": planning_priority,
            "best_impl_priority": best_impl_priority,
        }
        return entry, errors, False

    repo = best["repo"]
    number = best["number"]
    epic_key = best["epic_key"]

    if dry_run:
        entry = {
            "step": "eval_planning_tasks",
            "status": "ok",
            "planning_agent_launched": False,
            "dry_run": True,
            "actions": [f"would launch planner for {repo}#{number} ({epic_key})"],
        }
        return entry, errors, False

    # Move labels before triggering
    try:
        run_script([_find_script("gh-state-label.sh"), "set", repo, str(number),
                    "state:plan-awaiting-review"], dry_run=False)
        run_script([_find_script("gh-state-label.sh"), "remove", repo, str(number),
                    "state:planning"], dry_run=False)
    except RuntimeError as e:
        errors.append(_make_error("eval_planning_tasks", "gh_label_failed", str(e),
                                  "retried on the next run", repo=repo, issue=number))
        entry = {
            "step": "eval_planning_tasks",
            "status": "error",
            "planning_agent_launched": False,
        }
        return entry, errors, False

    # Trigger planning agent
    feature_branch = f"feature/{epic_key}"
    cmd_trigger = [_find_script("claude-trigger.sh"), repo, epic_key,
                   feature_branch, str(number)]
    rc, stdout, stderr, timed_out = run_check(cmd_trigger, dry_run=False, timeout=120)

    if rc != 0 and not timed_out:
        # Revert labels
        try:
            run_script([_find_script("gh-state-label.sh"), "set", repo, str(number),
                        "state:planning"], dry_run=False)
            run_script([_find_script("gh-state-label.sh"), "remove", repo, str(number),
                        "state:plan-awaiting-review"], dry_run=False)
        except RuntimeError:
            pass
        msg = (f"claude-trigger.sh exited {rc}: {stderr.strip()[-300:]}")
        errors.append(_make_error("eval_planning_tasks", "planner_launch_failed", msg,
                                  "labels reverted; retried on the next run",
                                  repo=repo, issue=number))
        entry = {
            "step": "eval_planning_tasks",
            "status": "error",
            "planning_agent_launched": False,
        }
        return entry, errors, False

    if timed_out:
        # Keep labels — requeue-planning.sh recovers after 12 hours
        msg = (f"claude-trigger.sh timed out after 120s; "
               f"labels kept; requeue-planning.sh recovers after 12h")
        errors.append(_make_error("eval_planning_tasks", "planner_launch_failed", msg,
                                  "claim kept; the sweep releases it after 12 hours",
                                  repo=repo, issue=number))
        entry = {
            "step": "eval_planning_tasks",
            "status": "error",
            "planning_agent_launched": False,
        }
        return entry, errors, False

    session_url = stdout.strip()
    planning_agent_launched = True

    # Best-effort: post session URL
    try:
        subprocess.run(
            ["gh", "api", "--method", "POST",
             f"/repos/wcjordan/{repo}/issues/{number}/comments",
             "-f", f"body=Planning session started: {session_url}"],
            capture_output=True, text=True, timeout=30, check=False
        )
    except Exception:
        pass

    entry = {
        "step": "eval_planning_tasks",
        "status": "ok",
        "planning_agent_launched": True,
        "epic_key": epic_key,
        "repo": repo,
    }
    return entry, errors, True


def build_run_log(run_id: str, timestamp: str, config: dict | None,
                  steps: list, errors: list) -> dict:
    status = "failure" if errors else "success"
    log: dict = {
        "run_id": run_id,
        "timestamp": timestamp,
        "status": status,
    }
    if config is not None:
        log["config"] = {
            "allowed_user_count": len(config.get("allowed_gh_users", [])),
            "projects": [{"repo": p["repo"]} for p in config.get("projects", [])],
        }
    log["steps"] = steps
    log["errors"] = errors
    return log


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true",
                        help="Print what would happen without writing to GitHub or starting agents."
                             " A new issue is listed for ingestion but not for planning.")
    parser.add_argument("--log-file", metavar="PATH",
                        help="Write run log to this file after each step (atomic tmp+rename)")
    parser.add_argument("--config", metavar="PATH",
                        default=str(SHARED / "config.yaml"),
                        help="Path to config.yaml (default: shared/config.yaml)")
    args = parser.parse_args()

    dry_run = args.dry_run
    log_file = args.log_file
    run_id = os.environ.get("BUILD_TAG", _now_iso())
    timestamp = _now_iso()

    steps: list[dict] = []
    errors: list[dict] = []
    config: dict | None = None

    def checkpoint():
        log = build_run_log(run_id, timestamp, config, steps, errors)
        if dry_run:
            log["dry_run"] = True
        _write_log_file(log_file, log)

    # Step 1: load config
    try:
        config, entry, errs = step_load_config(args.config)
    except Exception as e:
        entry = {"step": "load_config", "status": "error", "message": str(e)}
        errs = [_make_error("load_config", "config_load_failed", str(e),
                            "fix config.yaml and retry")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()
    if config is None:
        _emit_final(steps, errors, run_id, timestamp, config, dry_run, log_file)
        return 1 if errors else 0

    # Step 2: schedule check
    try:
        action, entry, errs = step_schedule_check(dry_run)
    except Exception as e:
        action, entry, errs = "error", {"step": "schedule_check", "status": "error", "message": str(e)}, [
            _make_error("schedule_check", "schedule_check_failed", str(e), "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()
    if action == "exit":
        _emit_final(steps, errors, run_id, timestamp, config, dry_run, log_file)
        return 0

    # Step 3: usage check
    try:
        usage_action, entry, errs = step_usage_check(dry_run)
    except Exception as e:
        usage_action, entry, errs = "error", {"step": "usage_check", "status": "error", "message": str(e)}, [
            _make_error("usage_check", "usage_check_failed", str(e), "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()
    if usage_action == "exit":
        _emit_final(steps, errors, run_id, timestamp, config, dry_run, log_file)
        return 0

    # Step 4: requeue and advance (run even if usage is over limit — just not step 5+)
    try:
        requeue_entries, requeue_errors = step_requeue_and_advance(dry_run)
    except Exception as e:
        requeue_entries = [{"step": "requeue_planning", "status": "error", "message": str(e)}]
        requeue_errors = [_make_error("requeue_planning", "shared_script_failed", str(e),
                                      "retried on the next run")]
    steps.extend(requeue_entries)
    errors.extend(requeue_errors)
    checkpoint()

    # Stop here if usage over limit
    if usage_action == "exit":
        _emit_final(steps, errors, run_id, timestamp, config, dry_run, log_file)
        return 1 if errors else 0

    # Step 5: poll new GH issues
    seen_impl_warnings: set = set()
    try:
        entry, errs = step_poll_gh_issues(config, dry_run)
    except Exception as e:
        entry = {"step": "poll_gh_issues", "status": "error", "message": str(e)}
        errs = [_make_error("poll_gh_issues", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    # Step 6: eval planning tasks
    try:
        entry, errs, planning_launched = step_eval_planning_tasks(
            config, dry_run, seen_impl_warnings)
    except Exception as e:
        entry = {"step": "eval_planning_tasks", "status": "error", "message": str(e)}
        errs = [_make_error("eval_planning_tasks", "shared_script_failed", str(e),
                            "retried on the next run")]
        planning_launched = False
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    _emit_final(steps, errors, run_id, timestamp, config, dry_run, log_file)
    return 1 if errors else 0


def _emit_final(steps: list, errors: list, run_id: str, timestamp: str,
                config: dict | None, dry_run: bool, log_file: str) -> None:
    log = build_run_log(run_id, timestamp, config, steps, errors)
    if dry_run:
        log["dry_run"] = True
    if errors:
        print("Errors:")
        for err in errors:
            print(f"  [{err['step']}] {err['kind']}: {err['message']}")
        print()
    print(json.dumps(log))
    _write_log_file(log_file, log)


if __name__ == "__main__":
    sys.exit(main())
