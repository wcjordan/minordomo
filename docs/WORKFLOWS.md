# Workflows

How work flows through the minordomo pipeline: status transitions, branching, spec documents, and task prioritization.

---

## GH Issue State Flows

Each epic is a GitHub Issue. Majordomo tracks state using pipeline labels on the issue, and progress
using an Implementation Stages checklist in the issue body.

### Epic State Transitions

```
(filed) → pipeline-ingested + state:planning
        → state:plan-awaiting-review   (planning agent launched; back to state:planning if it ends without a plan PR)
        → state:implementing           (plan PR merged; checklist created)
        → state:awaiting-final-review  (all stages pushed)
        → (closed)                     (feature PR merged)
```

| Label | Meaning |
|---|---|
| `pipeline-ingested` | Majordomo has ingested the issue (applied permanently) |
| `state:planning` | Waiting for a planning agent to run |
| `state:plan-awaiting-review` | Planning agent launched; waiting for plan PR to merge |
| `state:implementing` | Plan approved; checklist created; workers running |
| `stage-in-progress` | A worker job holds the claim for the current stage |
| `state:awaiting-final-review` | All stages pushed; feature PR needs finalizing/review |
| `needs-input` | The planning agent has questions, or an agent hit a blocker; paused until a human answers and removes the label |
| `state:blocked-untrusted-edit` | The issue body was last edited by someone not in `allowed_gh_users`; paused until an allowed user removes the label |
| `epic-key:<key>` | An explicit epic key set when the key was not derived from the issue title |
| `P0`–`P4` | Priority (`P0` is highest); `P2` is applied at ingestion if none is set |
| `backlog`, `skip` | Majordomo ignores the issue |
| `pipeline-failure` | Filed by the sweep job for a recurring pipeline failure; remove `backlog` to have it planned, or close as not planned to mute it permanently |
| `pipeline-heartbeat` | Marks the issue used as a heartbeat by the sweep; never ingested by Majordomo (`skip`). `shared/check-heartbeat.sh` alerts the owner if not updated for 10+ hours. |

If the worker hits a blocker requiring human input, it applies the `needs-input` label to the GH Issue
and releases the `stage-in-progress` claim so it can be re-claimed once the human resolves the blocker.

Before each Majordomo run, `shared/requeue-planning.sh` returns an issue to `state:planning` if its planning session
ended without a plan PR: either it asked questions, or it started over 12 hours ago and probably crashed. The issue
is planned again once `needs-input` is removed.

`shared/advance-finished-epics.sh` also runs then. It moves an epic to `state:awaiting-final-review` if all its stages
are ticked but it is still `state:implementing`, because the worker job died or could not change the label. Epics with
a `stage-in-progress` claim or `needs-input` are left alone.

---

## Branching Model

All merges across branches require a human-reviewed PR. Agents never merge directly.

```
<base_branch> (`base_branch` in shared/config.yaml; main)
└── feature/<epic-key>           (epic branch)
    ├── task/<epic-key>          (planning; spec doc PR → feature/<epic-key>)
    ├── commit: stage 1          (draft PR feature/<epic-key> → base opened here)
    ├── commit: stage 2
    └── commit: stage 3
```

- **Feature branch** — created by Majordomo before the planner runs; holds the spec doc (`docs/planning/<epic-key>-spec.md`) during implementation; the spec is deleted before the PR is marked ready
- **Task branches** — used by the planning agent only; named `task/<epic-key>`
- **Work branches** — used by cloud worker sessions; named `claude/<epic-key>-<UTC timestamp>`. One per session. Majordomo copies finished stage commits from the work branch to the feature branch, and deletes the work branches once the epic PR is merged.
- **task → feature PR** — the plan PR; opened ready for review (not draft); merging it approves the plan
- **feature → base PR** — one per epic. After the first stage is published, a draft PR is opened. Each stage adds one commit. When all stages are done, Majordomo cleans up the planning docs, writes the final title and description, and marks it ready; reviewed and merged by human
- **Partial branches** — `partial/<epic-key>-<stage>-<sha>` holds unfinished work from a stage that failed, was aborted, or whose `claude` process was stopped mid-run, for reference. Nothing deletes these automatically

**Jenkins workers** commit locally and never push. After each worker exits, `shared/publish-stage.sh` checks that it succeeded, folds its commits into one (tagged with an `Epic-Stage: <epic-key>/<N>` trailer), pushes the feature branch, ticks the checklist for that stage, and transitions labels when appropriate. If a stage fails, the run stops there; because finished stages are already ticked in the checklist, a later run resumes at the failed stage. If new commits were pushed to the feature branch while a stage ran, its commit is rebased onto them; if they conflict, the stage fails.

**Cloud workers** commit each stage and push it to their work branch (`claude/<epic-key>-<timestamp>`). On each Majordomo run, `shared/publish-cloud-stages.py` copies finished stage commits to the feature branch as the bot, running `shared/complete-stage.sh` for each one. The session does no GitHub bookkeeping — that is all Majordomo's job. See [`docs/setup/claude-cloud-worker-setup.md`](setup/claude-cloud-worker-setup.md) for how to enable cloud workers for a repo.

When `claude` exits non-zero in a Jenkins worker job, `shared/handle-worker-exit.py` saves any uncommitted work to a `partial/` branch and posts a comment on the epic's issue. If no earlier failure of the same stage occurred in the last 24 hours, the `stage-in-progress` claim is released and Majordomo retries the stage on its next run. If there was an earlier failure within 24 hours, the claim is kept and the sweep releases it after 12 hours, as it does for any stale claim. When a job is aborted or times out, partial work is saved best-effort and the claim is kept so the stage is not automatically restarted.

In this repo, CI (`.github/workflows/ci.yml`) doesn't run for plan PRs that only change `docs/planning/` and `docs/research/`, or for epic PRs while they are drafts. It runs when an epic PR is marked ready, and again on each later push, which cancels any run still going for an older commit.

Repos that only allow squash merges get one commit per epic on the base branch; the per-stage commits are for reviewing the PR.

---

## Spec Documents

The implementation plan lives as a markdown file on the feature branch (`docs/planning/<epic-key>-spec.md`). It is created by the planning agent on its task branch and arrives on the feature branch when the planning PR is merged.

Stages are the spec's `## Stage N: <title>` headings. During plan approval, Majordomo runs `shared/create-stage-checklist.py` on the merged spec doc to add an Implementation Stages checklist to the issue body, one item per stage.

When a stage's implementation reveals necessary changes to the plan, the spec doc is updated and included in that stage's commit, so later stages pick it up from the feature branch.

Before marking the feature→main PR ready, Majordomo runs `shared/run-finalizer.py`, which first reviews the planning and research documents for context worth preserving, updating general docs (README.md, CLAUDE.md, GETTING_AROUND.md, and others) as appropriate. After updating docs, it deletes `docs/planning/<EPIC_KEY>-spec.md` and `docs/research/<EPIC_KEY>/` from the feature branch. Planning and research artifacts do not land on the base branch. An epic with the `needs-input` label is not finalized; removing the label lets the next run proceed.

---

## When Majordomo Runs

The Majordomo job runs every 30 minutes via `shared/majordomo.py`. Each run:

1. Checks the schedule (`shared/check-schedule.py`) and exits early if outside the configured window.
2. Checks Claude usage (`shared/check-usage.py`); over the limit the run stops after item 3 (exits 0 if both maintenance scripts succeed, 1 if either fails; agent launches are skipped).
3. Requeues issues whose planning sessions ended without a plan PR (`shared/requeue-planning.sh`) and advances epics with all stages done to final review (`shared/advance-finished-epics.sh`).
4. Ingests new GH issues and labels them for planning.
5. Launches at most one planning agent for the highest-priority `state:planning` issue.
6. Creates stage checklists for `state:plan-awaiting-review` issues whose plan PRs have merged.
7. Publishes finished stages from cloud worker branches (`shared/publish-cloud-stages.py`).
8. Launches at most one worker for the top ready `state:implementing` epic.
9. Finalizes `state:awaiting-final-review` epics whose PRs are not yet ready (skips any with `needs-input`).
10. Finishes epics whose PRs have merged: closes the issue if GitHub hasn't already closed it on merge, deletes the epic's `feature/` and `claude/` branches, then removes the `state:awaiting-final-review` label. If a deletion fails, the run reports an error and keeps the label, and the next run tries again. Issues closed without a merged PR are left alone.

The script exits 0 when there is nothing to do and 1 when any step reports an error. The `--dry-run` flag reads GitHub and prints what would happen without making any changes.

---

## Prioritization

**Selecting a worker target:** `shared/gh-list-impl-ready.sh` surfaces all `state:implementing` epics with an unchecked stage, no `stage-in-progress` claim and no `needs-input` label. Majordomo ranks them:
1. Epics with at least one stage already ticked in the checklist (continuity)
2. Epic priority label: `P0` > `P1` > `P2` > `P3` > `P4`; an unlabelled epic counts as `P2`
3. Issue number (ascending) as a tiebreaker

Majordomo launches at most one worker per run via `minordomo-steps` (which runs all stages for the selected epic in sequence), and skips worker launch if a planning agent was launched that run. The `minordomo-step` job is retained for manual single-stage runs but is no longer triggered automatically by Majordomo.

**Planning agent priority guard:** Before launching a planning agent, Majordomo checks whether any higher-priority implementation work is available via `gh-list-impl-ready.sh`. If the best ready epic has a strictly lower numeric priority (0=P0 best) than the selected planning issue, the planning agent launch is deferred and worker launch handles implementation work instead. Equal priorities or no ready implementation epics → planning agent proceeds as normal.

Stage ordering within an epic is determined by the checklist order in the issue body — stages are ticked from top to bottom, and `gh-checklist.sh first-unchecked` returns the next stage number to run.

---

## Pipeline Heartbeat

The sweep job writes the current UTC timestamp to a `pipeline-heartbeat` issue in `minordomo` on every run (see `shared/update-heartbeat.sh`). If Jenkins or the sweep stops, this timestamp goes stale.

A GitHub Actions workflow (`.github/workflows/pipeline-heartbeat.yml`) runs `shared/check-heartbeat.sh` every 6 hours. If the heartbeat is over 10 hours old, it posts one comment mentioning the owner and exits 1 (failing the workflow). A second check within the same outage adds no further comment; a new outage after the sweep resumes produces a new comment.

The heartbeat issue has labels `skip` and `pipeline-heartbeat` so Majordomo never ingests it.

**To handle a pipeline-failure issue:** remove the `backlog` label to have Majordomo plan a fix, or close as `not planned` to mute the problem permanently. Reopening the issue unmutes it.

---

## Future Directions

- **GH Actions migration** — when ready, Jenkinsfile logic moves to workflow YAML; Majordomo, planning agent, worker, and sweep job code remain unchanged
- **Parallel workers** — Majordomo launches N workers; needs an atomic claim, since `gh-claim-stage.sh` is check-then-set
- **WIP commits** — if task failure rates or durations warrant it, introduce mid-task commits to reduce lost work on Jenkins crash
