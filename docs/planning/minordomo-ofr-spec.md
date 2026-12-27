# Implementation Plan: Replace beads with GitHub issues for task tracking

GH Issue: https://github.com/wcjordan/minordomo/issues/436

## Background

Beads (Dolt-backed task tracker) is replaced by GitHub Issues as the pipeline's only state store.
Each epic becomes one GH issue; its stages become a checkbox list in that issue body. Labels carry
the epic's overall state. All reads and writes go through shared scripts that use `gh api` REST.

Design decisions are recorded in `docs/research/minordomo-ofr/design-decisions.md`.

**Scope change (2026-12-27):** this epic ends at Stage 8. Removing beads (originally Stages 9 and 10) moved
to https://github.com/wcjordan/minordomo/issues/446, to be done once this version has run on `main` and
migrated the epics already in beads. Because all stages merge together, the result of Stage 8 is the first
version that runs in production.

**Revisions to Stages 1-6 (2026-12-27):** made after review and after planning moved to Claude cloud
sessions (`planning_mode: claude`). Where the stage descriptions below differ, this section wins:

- **Beads epics are migrated as a whole**, by `shared/migrate-beads-epics.py`, which `majordomo/Jenkinsfile`
  runs before `check-work-needed.py`. It sets the labels and checklist from the epic's beads and closes them.
  This replaces `gh-migrate-epic.sh` and all dual-read and dual-write logic in Majordomo's steps, which now
  read GitHub issues only. An epic with a Stage in progress stays in beads until that worker job finishes.
- **Epic keys are resolved, not re-derived.** `shared/resolve-epic-key.sh <repo> <number>` returns the
  `epic-key:` label (migrated epics keep their Story bead ID), else the key in an existing feature branch
  name, else a new key from the title. Never call `gh-epic-key.sh` directly.
- **`shared/gh-list-epics.sh <repo> <label>`** is the only way to list epics by label. It filters authors and
  returns `{number, title, epic_key, priority, needs_input}`. Use it in prompts and `check-work-needed.py`.
- **`shared/plan-pr-state.sh`** finds the plan PR by its base branch, whatever its `task/` branch is called.
- **`shared/requeue-planning.sh`** returns an issue to `state:planning` when its planning session asked
  questions or crashed. Cloud sessions cannot run the scripts in `shared/`, so they never set state labels.
- **The trust check uses GraphQL** (`lastEditedAt`, `editor`), because REST has no body-edit event. It
  therefore only works from Jenkins. Removing `state:blocked-untrusted-edit` accepts the edit.
- **The checklist** is recognised by its `## Implementation Stages` heading, not by a `---` line.
- **The sweep** no longer skips epics with an open feature PR: the draft PR is open from the first stage on.
- **The cloud planner prompt** takes only `EPIC_KEY`, `REPO`, `FEATURE_BRANCH` and `GH_ISSUE_NUMBER`. The
  routines fetch it from `main`, so it changes together with `claude-trigger.sh`.

---

## Stage 1: GH API foundation — labels, checklist, trust verification, epic key

### Description

Add five new shared scripts that abstract all GH-issue read/write operations the pipeline needs.
No existing code changes; existing pipeline keeps working. The scripts must pass `make test`.

**`shared/gh-epic-key.sh <repo> <issue-number> <title>`**
Prints `<repo>-<slug>-<issue-number>` where slug is the issue title lowercased with
non-alphanumeric runs replaced by `_`, leading/trailing `_` stripped.
Example: `minordomo replace beads` → `minordomo-replace_beads-436`.

**`shared/gh-state-label.sh <action> <repo> <issue-number> <label>`**
Actions: `set` (add label), `remove` (delete label), `has` (exit 0 if present, 1 if not).
Uses `gh api` REST (`POST /repos/.../issues/{number}/labels`, `DELETE ...`, `GET ...`).

**`shared/gh-checklist.sh <action> <repo> <issue-number> [args]`**
Actions:
- `create <spec-file>` — appends the Implementation Stages checklist (parsed from `## Stage N:` headings) to the issue body, below a `---` separator. Idempotent: does nothing if the separator already exists. Uses `PATCH /repos/.../issues/{number}` to update body.
- `tick <N>` — marks checklist item N (1-based) as `[x]`. Updates body via PATCH.
- `get <N>` — exits 0 if stage N is checked, 1 if unchecked, 2 if N out of range.
- `count` — prints the total number of checklist items.
- `first-unchecked` — prints the number of the first unchecked stage, or nothing if all done.
Before reading the checklist, delegates to `gh-verify-trusted-edit.sh` and exits non-zero if the check fails (trust gate).

**`shared/gh-verify-trusted-edit.sh <repo> <issue-number>`**
Fetches the issue's timeline events via `GET /repos/.../issues/{number}/timeline` and checks the
most recent `body_edited` event (if any) was authored by a login in `allowed_gh_users` (read from
`shared/config.yaml`). If a non-allowed edit is detected:
- Applies `state:blocked-untrusted-edit` label via `gh-state-label.sh set`.
- Posts a comment explaining what happened and that an allowed user must review and remove
  `state:blocked-untrusted-edit` to resume the pipeline.
- Exits 1.
If no body-edit event exists, or the last one was by an allowed user: exits 0.

**`shared/ensure-gh-labels.sh <repo>`**
Idempotently creates all pipeline labels on the target repo using `POST /repos/.../labels`.
Labels to create: `pipeline-ingested`, `stage-in-progress`, `state:planning`,
`state:plan-awaiting-review`, `state:implementing`, `state:awaiting-final-review`,
`state:blocked-untrusted-edit`. Skips any label that already exists (HTTP 422).

**Tests (bats):**
Add `test/bats/gh-epic-key.bats`, `test/bats/gh-state-label.bats`,
`test/bats/gh-checklist.bats`, `test/bats/gh-verify-trusted-edit.bats`,
`test/bats/ensure-gh-labels.bats` with mocked `gh` and `python3` where needed.

### Acceptance Criteria
- `shared/gh-epic-key.sh minordomo 436 "Replace beads with GitHub issues"` prints `minordomo-replace_beads_with_github_issues-436`
  (the design-decisions example used "replace beads" as a shortened title; the actual rule is a full slug of the full title)
- `gh-state-label.sh set` calls the correct REST endpoint; `gh-state-label.sh has` exits 0 for a present label
- `gh-checklist.sh create` appends a well-formed checklist and is idempotent
- `gh-checklist.sh tick 2` updates body to mark stage 2 `[x]`
- `gh-verify-trusted-edit.sh` exits 0 for an allowed user's edit and 1 (with label + comment) for a non-allowed edit
- `ensure-gh-labels.sh` creates missing labels and skips existing ones
- `make test` passes

---

## Stage 2: Stage claim and stale-sweep mechanics

### Description

Add the claim/release script and update the sweep job to handle the `stage-in-progress` label.
No Majordomo changes yet; existing sweep remains backward-compatible with beads.

**`shared/gh-claim-stage.sh <action> <repo> <issue-number>`**
Actions:
- `claim` — applies `stage-in-progress` label; exits 1 without applying if already present.
- `release` — removes `stage-in-progress` label (best-effort; swallows errors).
- `is-claimed` — exits 0 if `stage-in-progress` is present, 1 otherwise.

**Update `shared/sweep-stale-tasks.sh`** to add a GH-issue sweep alongside the existing beads sweep:
1. Fetch all issues with `stage-in-progress` label across all repos in `config.yaml` via `gh api`.
2. For each such issue, check the timestamp of the `labeled` event (from `/timeline`) for the
   most recent `stage-in-progress` application.
3. If the label is older than 12 hours and there is no open PR for the epic, the stage is stale:
   - Remove `stage-in-progress` via `gh-claim-stage.sh release`.
   - Post a comment on the issue explaining the reset.
   - If the stage was already published (commit trailer in feature branch), tick the checklist
     instead of just releasing the label.

The existing beads sweep logic is unchanged.

**Update `check-work-needed.py`** to include a check for `stage-in-progress` stale issues in the
sweep condition (so the sweep job is not skipped when there are stale GH stages to process).
Actually: `check-work-needed.py` runs before Majordomo, not before the sweep. The sweep job has
no equivalent skip gate. No `check-work-needed.py` change needed here.

**Tests (bats):**
Add `test/bats/gh-claim-stage.bats`.
Extend `test/bats/sweep-stale-tasks.bats` to cover the GH-issue stale path (mocking `gh api`).

### Acceptance Criteria
- `gh-claim-stage.sh claim` applies the label; a second call exits 1 without applying it again
- `gh-claim-stage.sh release` removes the label
- `sweep-stale-tasks.sh` removes a stale `stage-in-progress` label and posts a comment
- `sweep-stale-tasks.sh` ticks the checklist for a stage already pushed to the feature branch
- `make test` passes

---

## Stage 3: Workspace setup and stage identity

### Description

Update `setup-workspace.sh` to derive `EPIC_KEY` from the GH issue when available, falling back
to `get-story-key.sh` (beads). Change the commit trailer and planning branch name conventions.
Update `check-stage-pushed.sh` to recognise both trailer formats.

**`setup-workspace.sh` changes:**
- After `get-story-key.sh` runs (beads path), also attempt to call `gh-epic-key.sh` with the
  derived repo, issue number, and issue title to produce the canonical GH-based `EPIC_KEY`.
  If the GH-based key differs from the beads STORY_BEAD_ID, export both: `EPIC_KEY` (GH form)
  and `BEADS_STORY_ID` (old form, used only for backward-compat bead closes).
- Export new env vars: `STAGE_NUM` (integer, from `STAGE_NUM` parameter or derived from checklist)
  and `GH_ISSUE_NUMBER`.
- Planning branch: use `task/${EPIC_KEY}` as the branch name. If `task/${BEADS_TASK_ID}` already
  exists on the remote and `task/${EPIC_KEY}` does not, check out the old branch and rename it
  (`git branch -m` + `git push origin <old>:<new> --delete <old>`).

**`publish-stage.sh` changes:**
- Use `Epic-Stage: ${EPIC_KEY}/${STAGE_NUM}` as the commit trailer (replacing `Beads-Task: <id>`).
- Keep the existing bead-close logic for tasks that still have a `BEADS_TASK_ID` (backward compat).

**`shared/push-partial-work.sh` changes:**
- Use `partial/${EPIC_KEY}-${STAGE_NUM}-<sha>` branch name when `EPIC_KEY` and `STAGE_NUM` are set.
- Fall back to the existing `partial/${BEADS_TASK_ID}-<sha>` when only `BEADS_TASK_ID` is set.

**`shared/check-stage-pushed.sh` changes:**
- Check for `Epic-Stage: <epic_key>/<N>` trailer in addition to the existing `Beads-Task: <id>` check.
- Accept a new invocation form: `check-stage-pushed.sh <repo> <epic_key> <stage_num>` (using the
  new trailer), alongside the existing `<repo> <epic_key> <beads_task_id>` form.

**Tests (bats):**
Extend `test/bats/setup-workspace.bats` to cover the GH-derived EPIC_KEY path.
Extend `test/bats/publish-stage.bats` to verify the new trailer format.
Extend `test/bats/check-stage-pushed.bats` to verify both trailer formats.

### Acceptance Criteria
- `setup-workspace.sh` exports `EPIC_KEY` in `<repo>-<slug>-<issue-number>` form when a GH issue is found
- Planning branch is `task/<epic-key>` and existing `task/<beads-task-id>` branches are renamed
- Stage commits carry `Epic-Stage: <epic-key>/<N>` trailer
- `check-stage-pushed.sh` finds staged commits by either trailer format
- `partial/` branches use the new naming convention
- `make test` passes

---

## Stage 4: Issue ingestion → pipeline-ingested + state:planning

### Description

Update Majordomo Step 3 to write GH state labels for new issues instead of creating beads tasks.
New issues get `pipeline-ingested` + `state:planning` labels (no beads Story/Plan tasks created).
Existing beads tasks continue to work via dual-read in later steps (not changed here).

**`shared/list-new-issues.sh` changes:**
- Replace filter `'beads-ingested' in labels` with `'pipeline-ingested' in labels`.

**`shared/ensure-gh-labels.sh` calls:**
- `shared/list-new-issues.sh` calls `ensure-gh-labels.sh` for the repo before listing issues,
  so the pipeline labels exist before the first issue is ingested.

**`majordomo/system-prompt.md` Step 3 changes:**
- After listing new issues via `list-new-issues.sh`, for each issue:
  1. Apply `pipeline-ingested` label: `gh-state-label.sh set <repo> <number> pipeline-ingested`.
  2. Apply `state:planning` label: `gh-state-label.sh set <repo> <number> state:planning`.
  3. Set priority: derive `PRIORITY` via `extract_priority` from the issue's labels; apply the
     appropriate `P0`–`P4` label if none is already present.
  4. Do NOT create beads Story or Plan tasks.
- The run log step changes from `beads_story_task_creation_failed` / `beads_plan_task_creation_failed`
  to `gh_label_failed`.

**`shared/check-work-needed.py` `check_issues` function:**
- Update to filter on `pipeline-ingested` to identify already-ingested issues (matching the
  updated `list-new-issues.sh`).

**Tests:**
- Extend `test/bats/list-new-issues.bats` (or add it) to verify `pipeline-ingested` filter.
- Run `make test`.

### Acceptance Criteria
- A new GH issue filed by an allowed user gets `pipeline-ingested` + `state:planning` labels on the next Majordomo run, with no beads tasks created
- An already-ingested issue (carrying `pipeline-ingested`) is skipped by `list-new-issues.sh`
- Existing beads-based epics in flight continue to process normally (Steps 5/8 unchanged)
- `make test` passes

---

## Stage 5: Planning agent launch from GH issues (dual-read with lazy bead migration)

### Description

Update Majordomo Step 5 to find planning work from GH issues (primary) and beads plan tasks
(fallback). When a beads plan task is selected, lazily migrate it to GH state before launching.
Update the planning Jenkins job parameter from `BEADS_TASK_ID` to `EPIC_KEY`.

**`shared/gh-migrate-epic.sh <beads-story-id>`**
Lazily migrates a beads epic to GH tracking:
1. Reads the Story bead description to find the GH issue URL.
2. Calls `gh-state-label.sh set` to apply `pipeline-ingested` and `state:planning`.
3. Calls `ensure-gh-labels.sh` for the repo.
4. Outputs the EPIC_KEY (via `gh-epic-key.sh`).

This script is idempotent: if the GH issue already has `pipeline-ingested`, it re-derives and
prints the `EPIC_KEY` without re-labelling.

**`majordomo/system-prompt.md` Step 5 changes:**
1. Query GH issues with `state:planning` label across all projects:
   ```bash
   gh api "repos/wcjordan/<repo>/issues?labels=state:planning&state=open&per_page=100" --paginate
   ```
   Filter to `allowed_gh_users` authors. Build a candidate list with `EPIC_KEY`, priority
   (from `P0`–`P4` labels), and issue number.
2. Also query beads plan tasks (existing `list-plan-beads.sh`) as a fallback candidate list.
   For any beads plan task not already in the GH candidate list (by issue number), add it and
   call `gh-migrate-epic.sh` to get its `EPIC_KEY`.
3. Dedup: if the same issue appears in both lists, prefer the GH entry.
4. Priority guard (unchanged logic): select the best candidate; skip if higher-priority impl work exists.
5. Launch: `jenkins-trigger.sh minordomo-plan <EPIC_KEY>` (parameter name changes from `BEADS_TASK_ID`).
6. Apply `state:plan-awaiting-review` label: `gh-state-label.sh set <repo> <number> state:plan-awaiting-review`.
   Remove `state:planning`.
7. For beads-sourced candidates: `beads-write.sh update <plan-bead-id> --claim` (kept for backward compat).

**`minordomo-plan/Jenkinsfile` (or `shared/agent-pipeline.Jenkinsfile`):**
- Change parameter from `BEADS_TASK_ID` to `EPIC_KEY`.
- In `setup-workspace.sh`, use `EPIC_KEY` to derive the GH issue (reverse-lookup by label or by
  parsing the key) rather than a beads task ID.

**`shared/check-work-needed.py` `check_ready_tasks` → new function `check_planning_work`:**
- Add check for GH issues with `state:planning` label (alongside existing `list-plan-beads.sh` check).

**Tests:**
- Extend `test/bats/pipeline-helpers.bats` to cover `gh-migrate-epic.sh`.
- Extend prompt validation for updated Step 5 wording.
- `make test` passes.

### Acceptance Criteria
- Majordomo Step 5 launches the planning agent for a `state:planning` GH issue (with no beads task present)
- A legacy beads plan task is migrated (GH labels applied) before launch, with no duplicate launch
- The planning Jenkins job receives `EPIC_KEY` as its parameter
- `state:plan-awaiting-review` is applied to the issue after launch
- `make test` passes

---

## Stage 6: Plan approval → GH checklist creation + state:implementing

### Description

Update Majordomo Step 6 to create the implementation-stages checklist in the GH issue body when a
plan PR merges, and transition the issue to `state:implementing`. Also keep creating Stage beads
for in-flight beads epics (dual-write compat until Stage 9).

**`shared/create-stage-checklist.py <repo> <issue-number> <spec-file>`**
Wraps `gh-checklist.sh create`. Parses the spec doc's `## Stage N:` headings (same logic as
`create-stage-beads.py`) and writes the checklist to the GH issue body. Idempotent. Exits non-zero
on parse error.

**`majordomo/system-prompt.md` Step 6 changes:**
For each in-progress plan bead or `state:plan-awaiting-review` GH issue whose plan PR is merged:
1. Read the spec doc from the feature branch.
2. Create the GH checklist: `create-stage-checklist.py <repo> <number> <spec_path>`.
3. Set `state:implementing`: `gh-state-label.sh set <repo> <number> state:implementing`.
   Remove `state:plan-awaiting-review`.
4. For beads-backed epics: also run `create-stage-beads.py` and close the Plan bead (existing behavior).

The step now needs to find GH issues with `state:plan-awaiting-review` in addition to in-progress
Plan beads. Use `gh api "repos/.../issues?labels=state:plan-awaiting-review"`.

**`shared/check-work-needed.py` `check_merged_plans`:**
- Add check for `state:plan-awaiting-review` GH issues whose plan PR is merged.

**Tests:**
- Add `test/bats/create-stage-checklist.bats` (mocking `gh api`).
- Extend `test/bats/check-work-needed.bats` for the new merged-plan condition.
- `make test` passes.

### Acceptance Criteria
- After plan PR merges, the GH issue body gains an Implementation Stages checklist
- The issue transitions from `state:plan-awaiting-review` to `state:implementing`
- Plan bead and Stage beads are still created for beads-backed epics (dual-write compat)
- `create-stage-checklist.py` is idempotent (second run does not append a second checklist)
- `make test` passes

---

## Stage 7: Worker launch and publishing via GH issues (Majordomo Step 8)

### Description

Run implementation from the GH issue's checklist instead of beads: Majordomo Step 8, the worker jobs, the
worker prompt and `publish-stage.sh`. These change together because a worker launched for a GH epic has no
bead for the prompt or `publish-stage.sh` to read. There is no beads fallback: `migrate-beads-epics.py` has
already moved every epic that is not running.

**`shared/gh-list-impl-ready.sh`**
Lists epics ready for implementation across all repos in `config.yaml`. Uses `gh-list-epics.sh <repo>
state:implementing`, then leaves out epics with `needs_input`, epics whose issue has `stage-in-progress`, and
epics with no unchecked stage. Returns a JSON array with `epic_key`, `issue_number`, `repo`, `priority`,
`start_stage_num` and `has_done_stages` (`start_stage_num > 1`), sorted by `has_done_stages` descending, then
`priority`, then issue number. An epic whose checklist cannot be read is reported on stderr and left out.

**`majordomo/system-prompt.md`:**
- Step 8: take the first entry of `gh-list-impl-ready.sh`, claim it with `gh-claim-stage.sh claim`, then run
  `jenkins-trigger.sh minordomo-steps <epic_key> <start_stage_num>`. If the trigger fails, release the claim.
- Step 5's priority guard: use `gh-list-impl-ready.sh` instead of `list-impl-tasks-ready.sh`.
- Remove the `get-story-key.sh` helper from Step 4 if Steps 9 and 10 no longer need it (see Stage 8).

**`minordomo-steps/Jenkinsfile`:**
- Replace the `BEADS_TASK_ID` parameter with `EPIC_KEY` and `START_STAGE_NUM`.
- Loop from `START_STAGE_NUM` to `gh-checklist.sh count`, exporting `STAGE_NUM` for each stage.
- The claim is held for the whole job, not per stage, so Majordomo cannot launch a second worker between
  stages. `publish-stage.sh` is told whether another stage follows, and releases the claim only after the last.
- Replace the uses of beads IDs in report file names and remove the Beads Status stage.

**`shared/agent-pipeline.Jenkinsfile`** (the manual `minordomo-step` job and the Jenkins planner):
- Take `EPIC_KEY` and, for the worker, `STAGE_NUM`. Remove `BEADS_TASK_ID`, the `bd` calls and the Beads
  Status stage. The worker path claims the stage before it starts and stops if it is already claimed.

**`shared/setup-workspace.sh`:** in worker mode, export `STAGE_NUM` from the job parameter, and merge the base
branch only when `STAGE_NUM` is 1. Today the GH path always merges it, because it finds no closed siblings.

**`minordomo-step/system-prompt.md`:** read the stage from `$STAGE_NUM` and the spec doc instead of
`bd show $BEADS_TASK_ID`. Replace the beads rules with "never edit the checklist or state labels", and
`beads_task_id` in the run log with `epic_key` and `stage_num`.

**`shared/publish-stage.sh`:**
- Remove the bead status check, and the bead claim and close. Instead verify that the stage is unchecked.
- After pushing, run `gh-checklist.sh tick <repo> <issue_number> <STAGE_NUM>`. The push comes first: a stage
  is only ticked once its commit is on the feature branch.
- When no unchecked stage is left: set `state:awaiting-final-review`, then remove `state:implementing`.
- Release the claim if no further stage follows in this job.
- On failure keep the claim, so the stage is not relaunched every 30 minutes; the sweep releases it after 12 hours.

**`shared/worker-error-exit.sh`, `shared/apply-needs-input.sh` and `shared/claude-stop-hook.js`:** take the repo
and issue number instead of a beads ID, and release the claim. Both scripts set `needs-input`, which stops a
relaunch until a human responds.

**`shared/push-partial-work.sh`:** remove the `BEADS_TASK_ID` fallback.

**`shared/check-work-needed.py`:** `check_ready_tasks` and the priority guard in `check_planning_work` use
`gh-list-impl-ready.sh`.

**Tests:**
- Add `test/bats/gh-list-impl-ready.bats`.
- Extend `publish-stage.bats`, `jenkins-trigger.bats`, `setup-workspace.bats`, `check-work-needed.bats` and the
  tests of the exit scripts. GH mocks must use the REST field names (`user.login`, not `author.login`).
- `make test` passes.

### Acceptance Criteria
- Majordomo Step 8 launches the worker for a `state:implementing` issue with an unchecked stage
- `stage-in-progress` is applied before launching and stays until the job's last stage is published
- Planning is deferred when a higher-priority epic is ready for implementation
- A stage is ticked only after its commit is pushed; after the last one the issue is in `state:awaiting-final-review`
- A failed or crashed stage is retried without repeating finished stages
- The worker and its jobs run with no `bd` command
- `make test` passes

---

## Stage 8: Finalizing and closing epics via GH issues (Majordomo Steps 9 and 10)

### Description

Move the last Majordomo steps from beads to GH issues.

**`majordomo/system-prompt.md` Step 9:**
- List epics with `gh-list-epics.sh <repo> state:awaiting-final-review` instead of `list-story-beads.sh`, and
  use `epic-pr-state.sh` as today to decide whether the PR needs finalizing.
- Take the stage summaries from the checklist in the issue body.
- Leave `state:awaiting-final-review` in place until the PR merges, so Step 10 can find the epic.

**`majordomo/system-prompt.md` Step 10:**
- For the same epics, when `epic-pr-state.sh` reports `merged`: remove the state label and close the issue with
  `gh api --method PATCH`. Usually GitHub has already closed it through the PR's "Resolves:" line, and the epic
  is no longer listed; that needs no further action.

**`majordomo/system-prompt.md` elsewhere:** remove the remaining `bd`, `beads-write.sh` and `get-story-key.sh`
usage, including the Step 4 helper.

**`shared/check-work-needed.py`:** `check_stories` uses `gh-list-epics.sh <repo> state:awaiting-final-review` and
`epic-pr-state.sh`. Remove the helpers that are then unused.

**`majordomo/Jenkinsfile`:** remove the `check-bead-titles.py` call. Keep `bd bootstrap`, `bd dolt pull` and
`migrate-beads-epics.py`, which #446 removes.

**Docs:** update `CLAUDE.md`, `docs/GETTING_AROUND.md` and `docs/WORKFLOWS.md` to describe GitHub issue tracking
as the current model, and beads as read only for migration.

**Tests:**
- Extend `test/bats/check-work-needed.bats` for the updated `check_stories`.
- `make test` passes.

### Acceptance Criteria
- Majordomo Step 9 finalizes the PR for a `state:awaiting-final-review` issue
- Majordomo Step 10 closes the GH issue after the feature PR merges, if GitHub has not already
- A new issue can go from filed to merged with no `bd` command run for it. The only `bd` use left in a
  Majordomo run is migrating epics that are still in beads
- `make test` passes
