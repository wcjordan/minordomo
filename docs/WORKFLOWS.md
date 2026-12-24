# Workflows

How work flows through the minordomo pipeline: status transitions, branching, spec documents, and task prioritization.

---

## Beads Status Flows

### Plan Task

```
open → in_progress → closed
```

| Status | Meaning |
|---|---|
| open | Created by Majordomo (Step 3); available for a planning agent to claim |
| in_progress | Planning agent has claimed the task and is actively working |
| blocked | Waiting on a dependency (e.g. an upstream Plan task is not yet closed) |
| closed | Plan approved; Majordomo spun off Stage tasks (Step 6) |

Plan tasks live entirely in beads and are identified by the `Plan:` title prefix.

### Story

Story beads are container beads — they do not move through a status lifecycle. A Story bead is created `open` by Majordomo (Step 3) when a GH Issue is ingested and remains `open` throughout all planning and implementation work beneath it. Majordomo polls open Story beads (Step 9) to detect when all Stage children are closed and then finalizes the feature → base PR. The Story bead is closed (Step 10) after that PR merges.

### Stage (Implementation Task)

```
open → in_progress → closed
         ↓
        open  (needs-input revert)
```

| Status | Meaning |
|---|---|
| open | Created by Majordomo (Step 6) when the Plan bead is approved; no blockers remain |
| blocked | Earlier Stage sibling is not yet closed; `bd ready` excludes this task |
| in_progress | Claimed by Majordomo (Step 8) just before launching the worker, or by the worker job when it reaches this stage |
| closed | The stage's commit was pushed to the feature branch by the worker job (`shared/publish-stage.sh`) |

If the worker hits a blocker requiring human input, it applies the `needs-input` label to the GH Issue and moves the Stage bead back to `open` so it can be re-claimed once the human resolves the blocker. Stage tasks are identified by the `Stage N:` title prefix.

---

## Branching Model

All merges across branches require a human-reviewed PR. Agents never merge directly.

```
<base_branch> (bootstrap by default)
└── feature/story-bead-id        (Epic/Story branch)
    ├── task/story-bead-id.0     (planning task; spec doc PR → feature/story-bead-id)
    ├── commit: stage 1          (draft PR feature/story-bead-id → base opened here)
    ├── commit: stage 2
    └── commit: stage 3
```

- **Feature branch** — created by the planning agent; holds the spec doc (`docs/planning/story-bead-id-spec.md`) during implementation; the spec is deleted before the PR is marked ready
- **Task branches** — used by planning tasks only; named `task/<ticket-id>`
- **task → feature PR** — the plan PR; merging it approves the plan
- **feature → base PR** — one per epic. The worker job opens it as a draft after the first stage, and each stage adds one commit. When all stages are closed, Majordomo (Step 9) cleans up the planning docs, writes the final title and description, and marks it ready; reviewed and merged by human
- **Partial branches** — `partial/<ticket-id>-<sha>` holds unfinished work from a failed stage, for reference. Nothing deletes these automatically

Workers commit locally and never push. After each worker exits, `shared/publish-stage.sh` checks that it succeeded, folds its commits into one (tagged with a `Beads-Task: <ticket-id>` trailer), pushes the feature branch, claims the next stage, and closes this one. If a stage fails, the run stops there; because finished stages are already closed, a later run resumes at the failed stage. If new commits were pushed to the feature branch while a stage ran, its commit is rebased onto them; if they conflict, the stage fails.

Repos that only allow squash merges get one commit per epic on the base branch; the per-stage commits are for reviewing the PR.

---

## Spec Documents

The implementation plan lives as a markdown file on the feature branch (`docs/planning/story-bead-id-spec.md`). It is created by the planning agent on its task branch and arrives on the feature branch when the planning PR is merged.

Stage ordering is determined by the beads dependency chain wired by Majordomo during Plan Approval Spinoff (Step 6k); each stage N depends on stage N−1.

When a stage's implementation reveals necessary changes to the plan, the spec doc is updated and included in that stage's commit, so later stages pick it up from the feature branch.

Before marking the feature→main PR ready (Step 9), Majordomo first reviews the planning and research documents for context worth preserving, updating general docs (README.md, CLAUDE.md, GETTING_AROUND.md, and others) as appropriate. After updating docs, it deletes `docs/planning/<EPIC_KEY>-spec.md` and `docs/research/<EPIC_KEY>/` from the feature branch. Planning and research artifacts do not land on the base branch.

---

## When Majordomo Runs

The Majordomo job runs every 30 minutes, but only launches Claude when there is something to do. `shared/check-work-needed.py` checks GitHub and beads for the conditions each step acts on:

| Condition | Step |
|---|---|
| A GH issue has not been ingested | 3 |
| A Plan bead can be launched (open, no `needs-input`, not deferred by the priority guard) | 5 |
| The PR of an in-progress Plan bead was merged | 6 |
| A Stage bead can be launched (ready, no `needs-input`, no sibling in progress) | 8 |
| All of a Story's stages are closed and its PR is missing or not finalized | 9 |
| All of a Story's stages are closed and its PR was merged | 10 |

Work that is waiting on a human (a PR to review, a `needs-input` label) does not launch Claude. If a check fails, Claude is launched anyway so the problem is reported.

---

## Prioritization (Step 8)

**Selecting a worker target (Step 8):** `bd ready` surfaces all unblocked, unclaimed Stage tasks. Majordomo excludes tasks whose Epic has a Stage sibling `in_progress`, then ranks the remainder:
1. Tasks whose Epic has at least one Stage task already closed (continuity)
2. Epic priority label: `P0` > `P1` > `P2` > unlabelled

Majordomo launches at most one worker per run via `minordomo-steps` (which runs all stages for the selected Epic in sequence), and skips worker launch if a planning agent was launched that run. The `minordomo-step` job is retained for manual single-stage runs but is no longer triggered automatically by Majordomo.

**Planning agent priority guard (Step 5):** Before launching a planning agent, Majordomo checks whether any higher-priority implementation tasks are available in beads (`bd ready`). If the best unblocked, unclaimed implementation task has a strictly lower numeric priority (0=P0 best) than the selected planning task, the planning agent launch is deferred and Step 8 handles implementation work instead. Equal priorities or no beads-eligible implementation tasks → planning agent proceeds as normal.

Stage ordering and eligibility are entirely beads-based: `bd ready` surfaces only tasks with no open blockers (all prior Stage siblings closed). No explicit "Promote to Ready" step is needed — the beads dependency graph created during Plan Approval Spinoff (Step 6k) handles sequencing automatically.

---

## Future Directions

- **GH Actions migration** — when ready, Jenkinsfile logic moves to workflow YAML; Majordomo, planning agent, worker, and sweep job code remain unchanged
- **Parallel workers** — Majordomo launches N workers; `In Progress` transition is the atomic claim
- **WIP commits** — if task failure rates or durations warrant it, introduce mid-task commits to reduce lost work on Jenkins crash
