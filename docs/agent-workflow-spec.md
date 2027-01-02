# Claude Code Agent Workflow Spec

## Overview

A multi-agent system for autonomously picking up, planning, and implementing development tasks. The system is orchestrated by a **Majordomo script** (`shared/majordomo.py`) that runs on a schedule, evaluates work across projects, and launches **worker agents** to execute implementation tasks. A separate **planning agent** handles ticket grooming through an iterative human Q&A loop.

For repo structure, see [`GETTING_AROUND.md`](GETTING_AROUND.md). For branching model and task prioritization, see [`WORKFLOWS.md`](WORKFLOWS.md). For planned future work, see [`FUTURE_WORK.md`](FUTURE_WORK.md).

---

## Current Capabilities

### GH Issue Ingestion

Majordomo polls GitHub Issues on a schedule and labels each new Issue whose author is in the allowlist in `shared/config.yaml` with `state:planning` and, if it has no priority label, `P2`. Issues with `backlog` or `skip` labels are skipped. A `pipeline-ingested` label is applied to each Issue as an idempotency gate.

### Planning Agent Loop

Majordomo picks the highest-priority `state:planning` issue and launches the planning agent as a Claude Code cloud session. The planning agent researches the task, and either posts questions or produces a spec doc PR. Humans answer questions and approve spec docs via PR review. Before launching a planning agent, Majordomo checks `shared/gh-list-impl-ready.sh` for higher-priority implementation work and defers planning if there is any (planning priority guard). If a session ends without a plan PR, `shared/requeue-planning.sh` queues the issue for planning again.

### Plan Approval Spinoff

When a plan is approved (spec PR merged), Majordomo runs `shared/create-stage-checklist.py` on the spec doc from the feature branch, which adds an Implementation Stages checklist to the issue body with one item per `## Stage N:` section, then moves the issue to `state:implementing`. Checklist order is the stage order.

### Task Prioritization & Worker Selection

`shared/gh-list-impl-ready.sh` lists the `state:implementing` epics that have an unchecked stage, no `stage-in-progress` claim and no `needs-input` label. They are ranked by: continuity (epic with at least one stage already done) → priority label (P0 to P4, default P2) → issue number. Majordomo claims the first by applying `stage-in-progress`, then launches `minordomo-steps` from its first unchecked stage.

### Worker Agent

Workers implement each stage end-to-end. There are two kinds:

**Jenkins workers** (default) run in ephemeral Jenkins containers. They implement each stage as one or more local commits on the feature branch, updating the spec doc in the same commit if the plan changes. Before the first stage of an epic, `shared/setup-workspace.sh` merges the base branch into the feature branch to avoid drift.

**Cloud workers** run as Claude Code cloud sessions. They commit each stage and push it to a work branch (`claude/<epic-key>-<timestamp>`). The session handles all stages in one run, checking before each stage and each push that its branch is still the current one. Before staging begins, Majordomo merges the base branch into the feature branch.

A repo's worker kind is set via the `worker` field in `shared/config.yaml` (`jenkins` or `claude`; default `jenkins`). See [`docs/setup/claude-cloud-worker-setup.md`](setup/claude-cloud-worker-setup.md) for how to enable and operate cloud workers.

### Stage Publishing

**Jenkins:** After each worker exits, `shared/publish-stage.sh` folds the worker's commits into one, pushes it to the feature branch, opens the epic's draft PR if there isn't one, and ticks the stage in the checklist. After the last stage it moves the issue to `state:awaiting-final-review`.

**Cloud:** On each Majordomo run, `shared/publish-cloud-stages.py` copies finished stage commits from the cloud worker's work branch to the feature branch, running `shared/complete-stage.sh` for each stage. The cloud worker does not tick checklist items, open PRs, or change labels — Majordomo handles all of that.

Stages have no PRs of their own in either case; see the branching model in [`WORKFLOWS.md`](WORKFLOWS.md).

### Idle Skip

`shared/majordomo.py` checks GitHub state inline at each step and skips that step when there is nothing to do. The script exits 0 and does nothing when the schedule window is not active or no GH issues need action. When the usage limit is reached, it runs only `shared/requeue-planning.sh` and `shared/advance-finished-epics.sh`, then exits — 0 if both succeed, 1 if either fails. No separate check-before-launch step is needed.

### Feature → Main PRs

Each Epic has one feature→main PR, opened as a draft after its first stage. When all stages are done, Majordomo runs `shared/run-finalizer.py`, which uses Claude to review planning and research documents for context worth preserving, updates general docs as appropriate, writes the final PR title and body, then deletes `docs/planning/<EPIC_KEY>-spec.md` and `docs/research/<EPIC_KEY>/` from the feature branch so planning artifacts do not land on the base branch. An epic with the `needs-input` label is not finalized until the label is removed.

### State Tracking

GitHub Issues are the pipeline's state store: `state:` labels hold each epic's state, and the checklist in the issue body holds its progress. See [`WORKFLOWS.md`](WORKFLOWS.md) for the labels. Because the pipeline reads its instructions and checklist from the issue body, `shared/gh-verify-trusted-edit.sh` pauses an epic if someone outside `allowed_gh_users` last edited it.

### Stale Task Sweep

A dedicated Jenkins pipeline (`minordomo-sweep/Jenkinsfile`) runs `shared/run-sweep.sh` on a cron schedule (every 4 hours, on `main` only). `run-sweep.sh` runs three steps in sequence, even if an earlier one fails, and exits non-zero if any step fails:

1. **`shared/sweep-stale-tasks.sh`** — releases `stage-in-progress` claims that are more than 12 hours old, posting a comment on the issue, so that Majordomo relaunches the stage. If the stage's commit already reached the feature branch, it ticks the stage instead of commenting. Comment failures are logged but do not block the release. This script always exits 0 (partial success is better than aborting).
2. **`shared/file-failure-issues.py`** — reads recent failed Jenkins runs, classifies them into problems, and files or updates GitHub issues with the labels `backlog` and `pipeline-failure` for problems that recur. Also checks whether Majordomo has stopped running. On non-base branches, runs with `--dry-run` and writes nothing to GitHub.
3. **`shared/update-heartbeat.sh`** — updates the pipeline heartbeat GitHub issue with the current timestamp, so `check-heartbeat.sh` can detect if the sweep stops running.

After `file-failure-issues.py` runs, `run-sweep.sh` appends a structured error entry to the run log for any script that failed: step `stale_sweep` or `heartbeat`, kind `script_failed`. If the filer itself failed without writing a log, a `file_issues/script_failed` entry is appended first. The Jenkinsfile `post` block detects a missing or empty log on failure (indicating a setup error) and writes a `setup/job_failed` entry before setting the build description.

The build description is set from the run log, so later sweeps can match the sweep's own errors. The job sends a failure email on both `FAILURE` and `ABORTED` outcomes.

`failed-runs.py` classifies each failed build by reading the structured run log from `currentBuild.description`. When no run log is present, it falls back to the Jenkins Workflow API (`wfapi/describe`) to look up the name of the failed pipeline stage. Stage name lookup requires the Jenkins plugin **"Pipeline: REST API"** (`pipeline-rest-api`); without it, `wfapi/describe` returns HTTP 404 and the stage is classified as `unknown`. A failed `wfapi` request is recorded as a warning in the output (not an error), so the sweep exits 0 and the warning appears in the `read_jenkins` step of the sweep's run log.

### Documentation Librarian

A Claude Code cloud scheduled task runs weekly (Mondays at 09:07 UTC). It detects and repairs documentation drift in `docs/**/*.md`, `README.md`, and `CLAUDE.md` (excluding `docs/research/`, `docs/planning/`, and `docs/suggestions/`). Drift detection covers two types: **structural drift** (references to files or scripts that no longer exist; newly added files not yet documented) and **content drift** (descriptions that no longer match current code behavior). The Librarian also reads suggestion files written by pipeline agents to `docs/suggestions/`, integrates them into the appropriate documentation files, and deletes the suggestion files after integrating them. If any changes are needed, it creates a `librarian/YYYY-MM-DD` branch, commits all changes, pushes, and opens a PR to `main`. If no changes are needed or an open librarian PR already exists, it exits cleanly without creating a PR. See `docs/setup/librarian-scheduled-task-setup.md` for setup instructions.

### Token Usage Reporting

`shared/report-token-usage.py` summarises input/cache/output tokens and cost per job, written to the Jenkins build log.

---

## Majordomo Run Sequence

`shared/majordomo.py` runs these steps on each invocation:

1. `load_config` — load and validate `shared/config.yaml`
2. `schedule_check` — exit early if outside the configured schedule window
3. `usage_check` — check Claude usage; over the limit the run stops after step 4 (maintenance steps run, agent launches are skipped)
4. Run `shared/requeue-planning.sh` and `shared/advance-finished-epics.sh`
5. `poll_gh_issues` — ingest new GH issues: apply `pipeline-ingested`, `state:planning` and priority labels
6. `eval_planning_tasks` — evaluate `state:planning` issues and launch at most one planning agent (subject to the priority guard)
7. `create_impl_tasks` — create stage checklists for `state:plan-awaiting-review` epics whose plan PRs merged
8. `publish_cloud_stages` — copy finished stages from cloud worker branches to feature branches (`shared/publish-cloud-stages.py`)
9. `launch_worker` — launch a worker for the top ready epic via `shared/gh-list-impl-ready.sh` (skipped if a planner launched)
10. `check_story_completion` — finalize `state:awaiting-final-review` epics (runs `shared/run-finalizer.py`; skips `needs-input` epics)
11. `close_completed_epics` — finish epics whose feature PRs have merged, including those whose issue GitHub already closed: close the issue if it is open, delete the epic's branches, then remove `state:awaiting-final-review` (kept if a deletion fails, so the next run retries)
