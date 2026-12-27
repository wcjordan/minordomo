# Claude Code Agent Workflow Spec

## Overview

A multi-agent system for autonomously picking up, planning, and implementing development tasks. The system is orchestrated by a **Majordomo agent** that runs on a schedule, evaluates work across projects, and launches **worker agents** to execute implementation tasks. A separate **planning agent** handles ticket grooming through an iterative human Q&A loop.

For repo structure, see [`GETTING_AROUND.md`](GETTING_AROUND.md). For branching model and task prioritization, see [`WORKFLOWS.md`](WORKFLOWS.md). For planned future work, see [`FUTURE_WORK.md`](FUTURE_WORK.md).

---

## Current Capabilities

### GH Issue Ingestion

Majordomo polls GitHub Issues on a schedule and labels each new Issue whose author is in the allowlist in `shared/config.yaml` with `state:planning` and, if it has no priority label, `P2`. Issues with `backlog` or `skip` labels are skipped. A `pipeline-ingested` label is applied to each Issue as an idempotency gate.

### Planning Agent Loop

Majordomo picks the highest-priority `state:planning` issue and launches the planning agent, as a Claude Code cloud session or a Jenkins job depending on `planning_mode` in `shared/config.yaml`. The planning agent researches the task, and either posts questions or produces a spec doc PR. Humans answer questions and approve spec docs via PR review. Before launching a planning agent, Majordomo checks `shared/gh-list-impl-ready.sh` for higher-priority implementation work and defers planning if there is any (planning priority guard). If a session ends without a plan PR, `shared/requeue-planning.sh` queues the issue for planning again.

### Plan Approval Spinoff

When a plan is approved (spec PR merged), Majordomo runs `shared/create-stage-checklist.py` on the spec doc from the feature branch, which adds an Implementation Stages checklist to the issue body with one item per `## Stage N:` section, then moves the issue to `state:implementing`. Checklist order is the stage order.

### Task Prioritization & Worker Selection

`shared/gh-list-impl-ready.sh` lists the `state:implementing` epics that have an unchecked stage, no `stage-in-progress` claim and no `needs-input` label. They are ranked by: continuity (epic with at least one stage already done) → priority label (P0 to P4, default P2) → issue number. Majordomo claims the first by applying `stage-in-progress`, then launches `minordomo-steps` from its first unchecked stage.

### Worker Agent

Workers implement each stage as one or more local commits on the feature branch, updating the spec doc in the same commit if the plan changes. Before the first stage of an epic, `shared/setup-workspace.sh` merges the base branch into the feature branch to avoid drift.

### Stage Publishing

After each worker exits, `shared/publish-stage.sh` folds the worker's commits into one, pushes it to the feature branch, opens the epic's draft PR if there isn't one, and ticks the stage in the checklist. After the last stage it moves the issue to `state:awaiting-final-review`. Stages have no PRs of their own; see the branching model in [`WORKFLOWS.md`](WORKFLOWS.md).

### Idle Skip

`shared/check-work-needed.py` runs before each Majordomo run and skips launching Claude when no step has anything to act on.

### Feature → Main PRs

Each Epic has one feature→main PR, opened as a draft after its first stage. When all stages are done, Majordomo finalizes it and marks it ready for review. Before doing so, it reviews planning and research documents for context worth preserving, updates general docs as appropriate, then deletes `docs/planning/<EPIC_KEY>-spec.md` and `docs/research/<EPIC_KEY>/` from the feature branch so planning artifacts do not land on the base branch.

### State Tracking

GitHub Issues are the pipeline's state store: `state:` labels hold each epic's state, and the checklist in the issue body holds its progress. See [`WORKFLOWS.md`](WORKFLOWS.md) for the labels. Because the pipeline reads its instructions and checklist from the issue body, `shared/gh-verify-trusted-edit.sh` pauses an epic if someone outside `allowed_gh_users` last edited it. Epics still in beads, the previous store, are moved over by `shared/migrate-beads-epics.py` before each Majordomo run.

### Stale Task Sweep

A dedicated Jenkins pipeline (`minordomo-sweep/Jenkinsfile`) runs `shared/sweep-stale-tasks.sh` on a cron schedule (every 4 hours). It releases `stage-in-progress` claims that are more than 12 hours old, posting a comment on the issue, so that Majordomo relaunches the stage. If the stage's commit already reached the feature branch, it ticks the stage instead of commenting. It also resets stale tasks for any epics still in beads. Comment failures are logged but do not block the release. The job exits 0 even when some issues encounter errors (partial success is better than aborting the sweep).

### Documentation Librarian

A Claude Code cloud scheduled task runs weekly (Mondays at 09:07 UTC). It detects and repairs documentation drift in `docs/**/*.md`, `README.md`, and `CLAUDE.md` (excluding `docs/research/`, `docs/planning/`, and `docs/suggestions/`). Drift detection covers two types: **structural drift** (references to files or scripts that no longer exist; newly added files not yet documented) and **content drift** (descriptions that no longer match current code behavior). The Librarian also reads suggestion files written by pipeline agents to `docs/suggestions/`, integrates them into the appropriate documentation files, and deletes the suggestion files after integrating them. If any changes are needed, it creates a `librarian/YYYY-MM-DD` branch, commits all changes, pushes, and opens a PR to `main`. If no changes are needed or an open librarian PR already exists, it exits cleanly without creating a PR. See `docs/setup/librarian-scheduled-task-setup.md` for setup instructions.

### Token Usage Reporting

`shared/report-token-usage.py` summarises input/cache/output tokens and cost per job, written to the Jenkins build log.

---

## Majordomo Run Sequence (Steps 1–10)

The full step-by-step instructions live in `majordomo/system-prompt.md`. Summary:

1. Load config from `shared/config.yaml`
2. Check schedule and usage limits
3. Poll GitHub Issues → apply `pipeline-ingested`, `state:planning` and priority labels
4. *(skipped: the worker job publishes stages)*
5. Evaluate `state:planning` issues → launch planning agent if applicable (subject to planning priority guard)
6. Plan Approval Spinoff → create the stage checklist from approved spec docs
7. *(skipped: checklist order determines the next stage)*
8. Launch worker for the top ready epic via `shared/gh-list-impl-ready.sh`
9. Finalize feature→main PRs for epics in `state:awaiting-final-review` (includes doc review/cleanup)
10. Close completed epics' issues after the feature PR merges
