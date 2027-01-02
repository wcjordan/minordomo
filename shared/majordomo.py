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
                repo: str = None, issue: int = None, retried: bool = None) -> dict:
    err = {"step": step, "kind": kind, "message": message, "next": next_action}
    if repo is not None:
        err["repo"] = repo
    if issue is not None:
        err["issue"] = issue
    if retried is False:
        err["retried"] = False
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
    else:
        for proj in projects:
            worker = proj.get("worker")
            if worker is not None and worker not in ("jenkins", "claude"):
                problems.append(
                    f"projects[{proj['repo']}].worker must be 'jenkins' or 'claude', got {worker!r}"
                )

    worker_sessions = config.get("worker_sessions")
    if worker_sessions is not None:
        for field in ("stalled_hours", "max_attempts"):
            val = worker_sessions.get(field)
            if val is not None:
                try:
                    fval = float(val)
                    if fval <= 0:
                        raise ValueError
                except (TypeError, ValueError):
                    problems.append(
                        f"worker_sessions.{field} must be a positive number, got {val!r}"
                    )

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


def _run_shared_script(script_name: str, step_name: str, dry_run: bool) -> tuple[dict, list]:
    """Run a single shared script. Returns (log_entry, errors)."""
    cmd = [_find_script(script_name)]
    rc, stdout, stderr, timed_out = run_check(cmd, dry_run=dry_run)
    combined = (stdout + stderr).strip()
    if combined:
        print(combined)
    if rc != 0 or timed_out:
        msg = (f"{script_name} {'timed out' if timed_out else f'exited {rc}'}: "
               f"{stderr.strip()[-300:]}")
        return ({"step": step_name, "status": "error", "message": msg},
                [_make_error(step_name, "shared_script_failed", msg, "retried on the next run")])
    return {"step": step_name, "status": "ok"}, []


def step_publish_cloud_stages(config: dict, dry_run: bool) -> tuple[dict, list]:
    """Publish finished stages from cloud workers' work branches. Returns (log_entry, errors)."""
    errors = []
    epics_checked = 0
    epics_published = 0
    base_branch = config.get("base_branch", "main")

    for project in config["projects"]:
        repo = project["repo"]
        cmd = [_find_script("gh-list-epics.sh"), repo, "stage-in-progress"]
        try:
            stdout, _ = run_script(cmd, dry_run=False)
            epics = json.loads(stdout)
        except (RuntimeError, json.JSONDecodeError) as e:
            errors.append(_make_error("publish_cloud_stages", "list_epics_failed", str(e),
                                      "retried on the next run", repo=repo))
            continue

        for epic in epics:
            number = epic["number"]
            epic_key = epic["epic_key"]
            epics_checked += 1

            # Check if claim belongs to a cloud session (exit 0) or Jenkins (exit 1/2).
            rc_check, _, stderr_check, _ = run_check(
                [_find_script("worker_session.py"), "owns-claim", repo, str(number)],
                dry_run=False, timeout=30
            )
            if rc_check == 2:
                msg = (f"worker_session.py could not read GitHub for {repo}#{number}: "
                       f"{stderr_check.strip()[-200:]}")
                errors.append(_make_error("publish_cloud_stages", "claim_check_failed", msg,
                                          "retried on the next run", repo=repo, issue=number))
                continue
            if rc_check != 0:
                # Jenkins claim — skip
                continue

            if dry_run:
                print(f"[dry-run] would publish cloud stages for {repo}#{number} ({epic_key})")
                continue

            worker_sessions_cfg = config.get("worker_sessions") or {}
            stalled_hours = float(worker_sessions_cfg.get("stalled_hours", 3))
            max_attempts = int(worker_sessions_cfg.get("max_attempts", 2))
            cmd_publish = [_find_script("publish-cloud-stages.py"),
                           repo, base_branch, epic_key, str(number),
                           "--stalled-hours", str(stalled_hours),
                           "--max-attempts", str(max_attempts)]
            rc_pub, _, stderr_pub, timed_out_pub = run_check(
                cmd_publish, dry_run=False, timeout=300
            )
            if rc_pub != 0 or timed_out_pub:
                msg = (f"publish-cloud-stages.py "
                       f"{'timed out' if timed_out_pub else f'exited {rc_pub}'} "
                       f"for {repo}#{number} ({epic_key}): {stderr_pub.strip()[-300:]}")
                errors.append(_make_error("publish_cloud_stages", "publish_failed", msg,
                                          "retried on the next run", repo=repo, issue=number))
            else:
                epics_published += 1

    entry = {
        "step": "publish_cloud_stages",
        "status": "ok" if not errors else "error",
        "epics_checked": epics_checked,
        "epics_published": epics_published,
    }
    return entry, errors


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

    # Ensure feature branch exists before touching labels
    base_branch = config.get("base_branch", "main")
    feature_branch = f"feature/{epic_key}"
    rc_fb, stdout_fb, stderr_fb, timed_out_fb = run_check(
        [_find_script("ensure-feature-branch.sh"), repo, base_branch, epic_key],
        dry_run=False, timeout=60)
    if rc_fb != 0 or timed_out_fb:
        msg = (f"ensure-feature-branch.sh {'timed out' if timed_out_fb else f'exited {rc_fb}'}: "
               f"{stderr_fb.strip()[-300:]}")
        errors.append(_make_error("eval_planning_tasks", "ensure_feature_branch_failed", msg,
                                  "retried on the next run", repo=repo, issue=number))
        entry = {
            "step": "eval_planning_tasks",
            "status": "error",
            "planning_agent_launched": False,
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


def step_create_impl_tasks(config: dict, dry_run: bool) -> tuple[dict, list]:
    """Create stage checklists for approved plans. Returns (log_entry, errors)."""
    errors = []
    approved_plans_processed = 0
    checklists_created = 0

    for project in config["projects"]:
        repo = project["repo"]
        cmd = [_find_script("gh-list-epics.sh"), repo, "state:plan-awaiting-review"]
        try:
            stdout, _ = run_script(cmd, dry_run=False)
            epics = json.loads(stdout)
        except (RuntimeError, json.JSONDecodeError) as e:
            errors.append(_make_error("create_impl_tasks", "list_epics_failed", str(e),
                                      "retried on the next run", repo=repo))
            continue

        for epic in epics:
            number = epic["number"]
            epic_key = epic["epic_key"]

            cmd_state = [_find_script("plan-pr-state.sh"), repo, epic_key]
            try:
                stdout_state, _ = run_script(cmd_state, dry_run=False)
                plan_state = stdout_state.strip()
            except RuntimeError as e:
                errors.append(_make_error("create_impl_tasks", "plan_pr_state_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                continue

            if plan_state != "merged":
                continue

            approved_plans_processed += 1

            if dry_run:
                print(f"[dry-run] would create checklist for {repo}#{number} ({epic_key})")
                checklists_created += 1
                continue

            # Fetch spec doc from feature branch via gh api (no clone needed)
            spec_path = f"docs/planning/{epic_key}-spec.md"
            feature_branch = f"feature/{epic_key}"
            try:
                proc = subprocess.run(
                    ["gh", "api",
                     "-H", "Accept: application/vnd.github.raw+json",
                     f"/repos/wcjordan/{repo}/contents/{spec_path}?ref={feature_branch}"],
                    capture_output=True, text=True, timeout=30
                )
                if proc.returncode != 0:
                    raise RuntimeError(
                        f"gh api exited {proc.returncode}: {proc.stderr.strip()[-300:]}"
                    )
                spec_content = proc.stdout
            except (RuntimeError, subprocess.TimeoutExpired) as e:
                msg = str(e)
                errors.append(_make_error("create_impl_tasks", "fetch_spec_failed", msg,
                                          "retried on the next run", repo=repo, issue=number))
                continue

            tmp_path = None
            checklist_ok = False
            try:
                with tempfile.NamedTemporaryFile("w", suffix=".md", delete=False) as tmp:
                    tmp.write(spec_content)
                    tmp_path = tmp.name

                cmd_checklist = [_find_script("create-stage-checklist.py"),
                                 repo, str(number), tmp_path]
                try:
                    run_script(cmd_checklist, dry_run=False)
                    checklist_ok = True
                except RuntimeError as e:
                    errors.append(_make_error("create_impl_tasks", "checklist_failed", str(e),
                                              "retried on the next run", repo=repo, issue=number))
            finally:
                if tmp_path:
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass

            if not checklist_ok:
                continue

            # Move labels after successful checklist creation
            try:
                run_script([_find_script("gh-state-label.sh"), "set", repo, str(number),
                            "state:implementing"], dry_run=False)
                run_script([_find_script("gh-state-label.sh"), "remove", repo, str(number),
                            "state:plan-awaiting-review"], dry_run=False)
            except RuntimeError as e:
                errors.append(_make_error("create_impl_tasks", "gh_label_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                continue

            checklists_created += 1
            print(f"Created checklist for {repo}#{number} ({epic_key})")

    entry = {
        "step": "create_impl_tasks",
        "status": "ok" if not errors else "error",
        "approved_plans_processed": approved_plans_processed,
        "checklists_created": checklists_created,
    }
    return entry, errors


def _launch_cloud_worker(config: dict, repo: str, issue_number: int, epic_key: str,
                         start_stage_num: int, errors: list) -> tuple[dict, list]:
    """Launch a cloud worker session. Caller already holds the claim."""
    base_branch = config.get("base_branch", "main")
    cmd = [_find_script("launch-cloud-worker.py"),
           repo, base_branch, epic_key, str(issue_number), str(start_stage_num)]
    rc, _, stderr, timed_out = run_check(cmd, dry_run=False, timeout=180)

    if rc == 0:
        return ({"step": "launch_worker", "status": "ok",
                 "worker_launched": True,
                 "worker_kind": "claude",
                 "epic_key": epic_key,
                 "start_stage_num": start_stage_num,
                 "repo": repo}, errors)

    if timed_out:
        msg = "launch-cloud-worker.py timed out; claim kept; sweep releases it after 12h"
        errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                                  "claim kept; the sweep releases it after 12 hours",
                                  repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    if rc == 3:
        # Merge conflict — apply-needs-input.sh releases the claim
        conflict_msg = (
            f"Cloud worker could not start for {repo}#{issue_number} ({epic_key}) "
            f"stage {start_stage_num}: merge conflict merging base branch into feature branch. "
            f"Resolve the conflict manually and remove the needs-input label to retry."
        )
        subprocess.run(
            [_find_script("apply-needs-input.sh"), repo, str(issue_number), conflict_msg],
            capture_output=True, text=True, timeout=60, check=False
        )
        msg = f"launch-cloud-worker.py exited 3 (merge conflict): {stderr.strip()[-300:]}"
        errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                                  "needs-input applied; human must resolve merge conflict",
                                  repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    if rc == 4:
        msg = ("launch-cloud-worker.py timed out triggering cloud routine; "
               "session may be running; claim kept; sweep releases it after 12h")
        errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                                  "claim kept; the sweep releases it after 12 hours",
                                  repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    # rc == 1 (or unexpected): release claim, retry next run
    subprocess.run([_find_script("gh-claim-stage.sh"), "release", repo, str(issue_number)],
                   capture_output=True, text=True, timeout=30, check=False)
    msg = f"launch-cloud-worker.py exited {rc}: {stderr.strip()[-300:]}"
    errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                              "claim released; retried on the next run",
                              repo=repo, issue=issue_number))
    return ({"step": "launch_worker", "status": "error",
             "worker_launched": False}, errors)


def step_launch_worker(config: dict, dry_run: bool,
                       planning_launched: bool,
                       seen_impl_warnings: set) -> tuple[dict, list]:
    """Launch a worker for the first impl-ready epic. Returns (log_entry, errors)."""
    if planning_launched:
        return ({"step": "launch_worker", "status": "skipped",
                 "message": "planning agent launched this run"}, [])

    errors = []
    cmd_impl = [_find_script("gh-list-impl-ready.sh")]
    rc, stdout, stderr, timed_out = run_check(cmd_impl, dry_run=False)

    for line in stderr.splitlines():
        if line.startswith("gh-list-impl-ready:") and line not in seen_impl_warnings:
            seen_impl_warnings.add(line)
            errors.append(_make_error("launch_worker", "list_impl_ready_failed",
                                      line, "retried on the next run"))

    if rc != 0 or timed_out:
        msg = (f"gh-list-impl-ready.sh {'timed out' if timed_out else f'exited {rc}'}: "
               f"{stderr.strip()[-300:]}")
        errors.append(_make_error("launch_worker", "list_impl_ready_failed", msg,
                                  "retried on the next run"))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    try:
        impl_epics = json.loads(stdout)
    except json.JSONDecodeError:
        impl_epics = []

    if not impl_epics:
        return ({"step": "launch_worker", "status": "ok",
                 "worker_launched": False,
                 "message": "no ready epics found"}, errors)

    target = impl_epics[0]
    repo = target["repo"]
    issue_number = target["issue_number"]
    epic_key = target["epic_key"]
    start_stage_num = target["start_stage_num"]

    # Determine worker kind from project config
    worker_kind = next(
        (p.get("worker") for p in config.get("projects", []) if p["repo"] == repo),
        None
    ) or "jenkins"

    if dry_run:
        return ({"step": "launch_worker", "status": "ok",
                 "worker_launched": False,
                 "dry_run": True,
                 "actions": [f"would launch {worker_kind} worker for {repo}#{issue_number} "
                              f"({epic_key}) stage {start_stage_num}"]}, errors)

    # Claim the stage
    cmd_claim = [_find_script("gh-claim-stage.sh"), "claim", repo, str(issue_number)]
    rc_claim, _, stderr_claim, _ = run_check(cmd_claim, dry_run=False)
    if rc_claim != 0:
        msg = f"gh-claim-stage.sh exited {rc_claim}: {stderr_claim.strip()[-300:]}"
        errors.append(_make_error("launch_worker", "claim_failed", msg,
                                  "retried on the next run", repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    if worker_kind == "claude":
        return _launch_cloud_worker(
            config, repo, issue_number, epic_key, start_stage_num, errors
        )

    # Trigger the Jenkins job
    cmd_trigger = [_find_script("jenkins-trigger.sh"), "minordomo-steps",
                   epic_key, str(start_stage_num)]
    rc_trig, _, stderr_trig, timed_out_trig = run_check(cmd_trigger, dry_run=False, timeout=120)

    if rc_trig != 0 and not timed_out_trig:
        # Release claim — trigger failed, next run should retry
        subprocess.run([_find_script("gh-claim-stage.sh"), "release", repo, str(issue_number)],
                       capture_output=True, text=True, timeout=30, check=False)
        msg = f"jenkins-trigger.sh exited {rc_trig}: {stderr_trig.strip()[-300:]}"
        errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                                  "claim released; retried on the next run",
                                  repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    if timed_out_trig:
        msg = ("jenkins-trigger.sh timed out after 120s; "
               "claim kept; sweep releases it after 12h")
        errors.append(_make_error("launch_worker", "worker_launch_failed", msg,
                                  "claim kept; the sweep releases it after 12 hours",
                                  repo=repo, issue=issue_number))
        return ({"step": "launch_worker", "status": "error",
                 "worker_launched": False}, errors)

    return ({"step": "launch_worker", "status": "ok",
             "worker_launched": True,
             "worker_kind": "jenkins",
             "epic_key": epic_key,
             "start_stage_num": start_stage_num,
             "repo": repo}, errors)


def step_check_story_completion(config: dict, dry_run: bool,
                                run_start: float,
                                progress_entry: dict = None,
                                progress_checkpoint=None) -> tuple[dict, list]:
    """Run finalizer for awaiting-final-review epics whose PR is not yet ready. Returns (log_entry, errors)."""
    import time
    errors = []
    epics_checked = 0
    epics_finalized = 0
    ready_pr_urls: list = []
    base_branch = config.get("base_branch", "main")
    cutoff_hit = False

    for project in config["projects"]:
        if cutoff_hit:
            break
        repo = project["repo"]
        cmd = [_find_script("gh-list-epics.sh"), repo, "state:awaiting-final-review"]
        try:
            stdout, _ = run_script(cmd, dry_run=False)
            epics = json.loads(stdout)
        except (RuntimeError, json.JSONDecodeError) as e:
            errors.append(_make_error("check_story_completion", "list_epics_failed", str(e),
                                      "retried on the next run", repo=repo))
            continue

        for epic in epics:
            number = epic["number"]
            epic_key = epic["epic_key"]

            if epic.get("needs_input"):
                continue

            # Check PR state
            cmd_state = [_find_script("epic-pr-state.sh"), repo, base_branch, epic_key]
            try:
                stdout_state, _ = run_script(cmd_state, dry_run=False)
                pr_info = json.loads(stdout_state)
                pr_state = pr_info.get("state")
            except (RuntimeError, json.JSONDecodeError) as e:
                errors.append(_make_error("check_story_completion", "pr_state_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                continue

            if pr_state not in ("none", "in_progress"):
                continue

            epics_checked += 1

            if dry_run:
                print(f"[dry-run] would finalize {repo}#{number} ({epic_key})")
                continue

            # 25-minute cutoff: GitHub tokens only guaranteed ~45 min from start
            elapsed = time.time() - run_start
            if elapsed >= 25 * 60:
                print(f"Skipping finalize of {repo}#{number}: run is {elapsed:.0f}s old (25-min cutoff)")
                cutoff_hit = True
                break

            # Run the finalizer
            cmd_finalize = [
                _find_script("run-finalizer.py"),
                repo, base_branch, epic_key, str(number),
            ]
            rc, stdout, stderr, timed_out = run_check(cmd_finalize, dry_run=False, timeout=1020)
            if rc != 0 or timed_out:
                msg = (f"run-finalizer.py {'timed out' if timed_out else f'exited {rc}'}: "
                       f"{stderr.strip()[-300:]}")
                errors.append(_make_error("check_story_completion", "finalize_failed", msg,
                                          "retried on the next run", repo=repo, issue=number))
                continue

            # Extract the "ready <url>" line from stdout
            for line in stdout.splitlines():
                if line.startswith("ready "):
                    url = line[len("ready "):].strip()
                    if url:
                        ready_pr_urls.append(url)
                        break

            epics_finalized += 1
            print(f"Finalized {repo}#{number} ({epic_key})")

            # Checkpoint so the PR URL is announced even if the run is killed later
            if progress_entry is not None:
                progress_entry["ready_pr_urls"] = list(ready_pr_urls)
                progress_entry["epics_finalized"] = epics_finalized
                progress_entry["epics_checked"] = epics_checked
                if progress_checkpoint:
                    progress_checkpoint()

    entry = {
        "step": "check_story_completion",
        "status": "ok" if not errors else "error",
        "epics_checked": epics_checked,
        "epics_finalized": epics_finalized,
        "ready_pr_urls": ready_pr_urls,
    }
    return entry, errors


def step_close_completed_epics(config: dict, dry_run: bool) -> tuple[dict, list]:
    """Finish epics whose feature PRs are merged. Returns (log_entry, errors).

    Closes the issue if it is still open, deletes the epic's branches and removes
    state:awaiting-final-review. GitHub usually closes the issue itself when the PR is merged, so
    closed issues are included. Epics whose PR was not merged are left alone.
    """
    errors = []
    epics_checked = 0
    epics_closed = 0
    epics_skipped = 0
    base_branch = config.get("base_branch", "main")

    for project in config["projects"]:
        repo = project["repo"]
        cmd = [_find_script("gh-list-epics.sh"), repo, "state:awaiting-final-review", "all"]
        try:
            # The script resolves each epic's key in turn. If a large backlog of closed epics timed
            # out, it would time out on every later run too, so allow longer than the default.
            stdout, _ = run_script(cmd, dry_run=False, timeout=300)
            epics = json.loads(stdout)
        except (RuntimeError, json.JSONDecodeError) as e:
            errors.append(_make_error("close_completed_epics", "list_epics_failed", str(e),
                                      "retried on the next run", repo=repo))
            continue

        for epic in epics:
            number = epic["number"]
            epic_key = epic["epic_key"]
            is_open = epic["state"] == "open"
            epics_checked += 1

            cmd_state = [_find_script("epic-pr-state.sh"), repo, base_branch, epic_key]
            try:
                stdout_state, _ = run_script(cmd_state, dry_run=False)
                pr_info = json.loads(stdout_state)
                pr_state = pr_info.get("state")
            except (RuntimeError, json.JSONDecodeError) as e:
                errors.append(_make_error("close_completed_epics", "pr_state_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                epics_skipped += 1
                continue

            if pr_state != "merged":
                epics_skipped += 1
                continue

            if dry_run:
                print(f"[dry-run] would {'close' if is_open else 'clean up'} {repo}#{number} ({epic_key})")
                epics_closed += 1
                continue

            # Close the issue, unless GitHub already did
            if is_open:
                try:
                    proc = subprocess.run(
                        ["gh", "api", "--method", "PATCH",
                         f"/repos/wcjordan/{repo}/issues/{number}",
                         "-f", "state=closed"],
                        capture_output=True, text=True, timeout=30
                    )
                    if proc.returncode != 0 and "already" not in proc.stderr.lower():
                        if "404" not in proc.stderr:
                            raise RuntimeError(
                                f"gh api exited {proc.returncode}: {proc.stderr.strip()[-300:]}"
                            )
                except (RuntimeError, subprocess.TimeoutExpired) as e:
                    errors.append(_make_error("close_completed_epics", "gh_close_failed", str(e),
                                              "retried on the next run", repo=repo, issue=number))
                    epics_skipped += 1
                    continue

            # Delete feature and work branches
            try:
                run_script([_find_script("delete-epic-branches.sh"), repo, epic_key],
                           dry_run=False, timeout=60)
            except RuntimeError as e:
                errors.append(_make_error("close_completed_epics", "branch_delete_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                epics_skipped += 1
                continue

            # Remove the label last: it is what makes a later run find this epic and retry it
            try:
                run_script([_find_script("gh-state-label.sh"), "remove", repo, str(number),
                            "state:awaiting-final-review"], dry_run=False)
            except RuntimeError as e:
                errors.append(_make_error("close_completed_epics", "gh_label_failed", str(e),
                                          "retried on the next run", repo=repo, issue=number))
                epics_skipped += 1
                continue

            epics_closed += 1
            print(f"{'Closed' if is_open else 'Cleaned up'} {repo}#{number} ({epic_key})")

    entry = {
        "step": "close_completed_epics",
        "status": "ok" if not errors else "error",
        "epics_checked": epics_checked,
        "epics_closed": epics_closed,
        "epics_skipped": epics_skipped,
    }
    return entry, errors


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

    import time as _time
    dry_run = args.dry_run
    log_file = args.log_file
    run_id = os.environ.get("BUILD_TAG", _now_iso())
    timestamp = _now_iso()
    run_start = _time.time()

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

    # Steps 4a-4c run even if usage is over limit — just not step 5+.

    # Step 4a: requeue planning
    try:
        entry, errs = _run_shared_script("requeue-planning.sh", "requeue_planning", dry_run)
    except Exception as e:
        entry = {"step": "requeue_planning", "status": "error", "message": str(e)}
        errs = [_make_error("requeue_planning", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    # Step 4b: publish cloud stages (before advance-finished-epics so it can see the updates)
    try:
        entry, errs = step_publish_cloud_stages(config, dry_run)
    except Exception as e:
        entry = {"step": "publish_cloud_stages", "status": "error", "message": str(e)}
        errs = [_make_error("publish_cloud_stages", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    # Step 4c: advance finished epics
    try:
        entry, errs = _run_shared_script(
            "advance-finished-epics.sh", "advance_finished_epics", dry_run
        )
    except Exception as e:
        entry = {"step": "advance_finished_epics", "status": "error", "message": str(e)}
        errs = [_make_error("advance_finished_epics", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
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

    # Step 7: create impl tasks (checklists for approved plans)
    try:
        entry, errs = step_create_impl_tasks(config, dry_run)
    except Exception as e:
        entry = {"step": "create_impl_tasks", "status": "error", "message": str(e)}
        errs = [_make_error("create_impl_tasks", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    # Step 8: launch worker
    try:
        entry, errs = step_launch_worker(config, dry_run, planning_launched, seen_impl_warnings)
    except Exception as e:
        entry = {"step": "launch_worker", "status": "error", "message": str(e)}
        errs = [_make_error("launch_worker", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps.append(entry)
    errors.extend(errs)
    checkpoint()

    # Finalize epics whose PR is not yet ready
    # Pre-append a placeholder so progress checkpoints write the URL immediately.
    check_story_placeholder: dict = {
        "step": "check_story_completion",
        "status": "in_progress",
        "epics_checked": 0,
        "epics_finalized": 0,
        "ready_pr_urls": [],
    }
    steps.append(check_story_placeholder)
    try:
        entry, errs = step_check_story_completion(
            config, dry_run, run_start,
            progress_entry=check_story_placeholder,
            progress_checkpoint=checkpoint,
        )
    except Exception as e:
        entry = {"step": "check_story_completion", "status": "error", "message": str(e)}
        errs = [_make_error("check_story_completion", "shared_script_failed", str(e),
                            "retried on the next run")]
    steps[-1] = entry  # replace placeholder with final entry
    errors.extend(errs)
    checkpoint()

    # Step 10: close completed epics
    try:
        entry, errs = step_close_completed_epics(config, dry_run)
    except Exception as e:
        entry = {"step": "close_completed_epics", "status": "error", "message": str(e)}
        errs = [_make_error("close_completed_epics", "shared_script_failed", str(e),
                            "retried on the next run")]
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
