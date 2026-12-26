# Implementation Plan: Replace beads with GitHub issues for task tracking

GH Issue: https://github.com/wcjordan/minordomo/issues/436

## Background

Beads (Dolt-backed task tracker) is replaced by GitHub Issues as the pipeline's only state store.
Each epic becomes one GH issue; its stages become a checkbox list in that issue body. Labels carry
the epic's overall state. All reads and writes go through shared scripts that use `gh api` REST.

Design decisions are recorded in `docs/research/minordomo-ofr/design-decisions.md`.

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

## Stage 7: Worker launch via GH issues (Majordomo Step 8)

### Description

Update Majordomo Step 8 to find implementation work from GH issues (primary) and beads ready
tasks (fallback). The Jenkins worker job parameters change from `BEADS_TASK_ID` to `EPIC_KEY` +
`START_STAGE_NUM`. Lazy migration handles beads-tracked stages at claim time.

**`shared/gh-list-impl-ready.sh`**
Lists GH issues ready for implementation: `state:implementing` label, no `stage-in-progress`
label, `first-unchecked` stage exists. Uses `gh api`. Returns JSON with `epic_key`, `issue_number`,
`repo`, `priority`, `start_stage_num` per issue.

**`majordomo/system-prompt.md` Step 8 changes:**
1. Run `gh-list-impl-ready.sh` for each project repo to get GH-based candidates.
2. Also run `list-impl-tasks-ready.sh` for beads-based candidates (dual-read).
   For beads candidates, call `gh-migrate-epic.sh` to get their `EPIC_KEY` and issue number.
   If the GH issue already has `state:implementing` (already migrated), use GH as source of truth.
3. Dedup by issue number. Prefer GH entry.
4. Needs-input check (unchanged): skip issues carrying `needs-input`.
5. In-progress sibling check (GH path): skip if `stage-in-progress` label is present.
6. Claim: `gh-claim-stage.sh claim <repo> <number>`.
7. Trigger: `jenkins-trigger.sh minordomo-steps <EPIC_KEY> <START_STAGE_NUM>`.
8. For beads-backed candidates still in dual-mode: also `beads-write.sh update <bead-id> --claim`.

**`minordomo-steps/Jenkinsfile` changes:**
- Add parameters `EPIC_KEY` and `START_STAGE_NUM` alongside existing `BEADS_TASK_ID` (kept as
  fallback; if `EPIC_KEY` is provided it takes precedence).
- When `EPIC_KEY` is set: use `gh-checklist.sh count` and `first-unchecked` to find the stage
  range; loop from `START_STAGE_NUM` to end, running claude for each stage.

**`shared/jenkins-trigger.sh` changes:**
- Accept an optional third argument `<stage_num>` and pass it as `START_STAGE_NUM` parameter.

**`shared/check-work-needed.py` `check_ready_tasks`:**
- Add `check_gh_impl_ready` check using `gh-list-impl-ready.sh`.

**Tests:**
- Add `test/bats/gh-list-impl-ready.bats`.
- Extend `test/bats/jenkins-trigger.bats` for the new `START_STAGE_NUM` parameter.
- `make test` passes.

### Acceptance Criteria
- Majordomo Step 8 launches the worker for a `state:implementing` GH issue with an unchecked stage
- `stage-in-progress` is applied before launching; a second concurrent Majordomo run would not double-launch
- A legacy beads-ready stage is migrated and launched via `EPIC_KEY` + `START_STAGE_NUM`
- `make test` passes

---

## Stage 8: publish-stage.sh → checklist tick + Steps 9/10 label transitions

### Description

Update `publish-stage.sh` to tick the GH issue checklist after pushing the stage commit. Update
Majordomo Steps 9 and 10 to use GH labels instead of beads for epic state.

**`publish-stage.sh` changes:**
1. After pushing the stage commit to the feature branch, call:
   `gh-checklist.sh tick ${STAGE_NUM} <repo> <gh_issue_number>` to mark the stage done.
2. After ticking, check if all stages are done (`gh-checklist.sh first-unchecked` returns empty):
   - If all done: `gh-state-label.sh set state:awaiting-final-review` + remove `state:implementing`.
3. Release the claim: `gh-claim-stage.sh release <repo> <gh_issue_number>`.
4. Keep the existing beads close (`beads-write.sh close`) for tasks with a `BEADS_TASK_ID`.

**`shared/epic-pr-state.sh` changes:**
- Now also accepts GH issue-based epics: when called with an EPIC_KEY that maps to a GH issue,
  derive the feature branch as `feature/<epic_key>` and use the same PR-state logic. No change
  needed if the script is already using the EPIC_KEY to look up PRs.

**`majordomo/system-prompt.md` Step 9 changes:**
- In addition to `list-story-beads.sh`, find GH issues with `state:awaiting-final-review` label.
- For each, run `finalize-epic-pr.sh` to mark the PR ready for review.
- Transition GH label: `state:awaiting-final-review` → no state label (epic complete, PR is ready).

**`majordomo/system-prompt.md` Step 10 changes:**
- In addition to `list-story-beads.sh`, find GH issues whose feature PR has been merged.
- For GH-tracked epics: remove any residual state labels; close the GH issue via `gh api PATCH
  /repos/.../issues/{number}` with `state: "closed"`.

**`shared/check-work-needed.py`:**
- Update `check_stories` to also check GH issues with `state:awaiting-final-review` or merged PRs.

**Tests:**
- Extend `test/bats/publish-stage.bats` to verify checklist tick, state transition, and claim release.
- Extend `test/bats/check-work-needed.bats` for the updated `check_stories`.
- `make test` passes.

### Acceptance Criteria
- After `publish-stage.sh` completes, the stage is ticked in the GH issue checklist and `stage-in-progress` is removed
- When the last stage is ticked, `state:awaiting-final-review` is applied
- Majordomo Step 9 finalizes the PR for a `state:awaiting-final-review` issue
- Majordomo Step 10 closes the GH issue after the feature PR merges
- An issue can go from `state:planning` to closed GH issue with no `bd` command run
- `make test` passes

---

## Stage 9: Remove beads from all shared scripts, Majordomo, and check-work-needed

### Description

Stop reading from beads. Remove all `bd` calls from shared scripts and Majordomo. Remove
beads-specific scripts that have GH equivalents. The pipeline fully runs on GH issues.
Stage 10 (this epic's final stage) will remove beads from Jenkinsfiles, Dockerfile, and
the `.beads/` directory.

**Scripts to delete** (and their bats test files):
- `shared/beads-write.sh` → `test/bats/` (no equivalent needed)
- `shared/list-plan-beads.sh` → `test/bats/list-plan-beads.bats`
- `shared/list-story-beads.sh`
- `shared/list-impl-tasks-ready.sh` → `test/bats/list-impl-tasks-ready.bats`
- `shared/list-story-stage-tasks.sh`
- `shared/get-story-key.sh` → `test/bats/get-story-key.bats`
- `shared/create-stage-beads.py` → `test/bats/create-stage-beads.bats`
- `shared/check-bead-titles.py` → `test/bats/check-bead-titles.bats`

**Scripts to update (remove `bd` calls):**
- `shared/setup-workspace.sh` — remove `bd bootstrap`, `bd dolt show`, `bd dolt pull`, `bd show`;
  use the GH-based derivation path only.
- `shared/sweep-stale-tasks.sh` — remove all beads-read logic; GH-only sweep.
- `shared/apply-needs-input.sh` — remove `beads-write.sh update --status open`; replace with
  GH label changes (`remove state:planning|implementing`, `add needs-input`).
- `shared/planner-error-exit.sh` — remove `beads-write.sh update --status open`.
- `shared/worker-error-exit.sh` — remove `beads-write.sh update --status open`.
- `shared/pipeline-helpers.sh` — remove `beads_task_id_by_title` function; keep `extract_priority`
  and `has_needs_input`.
- `shared/publish-stage.sh` — remove all beads verify/close logic; GH-only.
- `shared/check-work-needed.py` — remove all `bd list` / `bd ready` subprocess calls;
  GH-only checks. Update to match the final Majordomo step set.

**`majordomo/system-prompt.md`:**
- Remove all beads references from Steps 3, 5, 6, 8, 9, 10.
- Remove the `bd show` helper from Step 4.
- Remove `check-bead-titles.py` reference.

**`minordomo-sweep/Jenkinsfile`:**
- Remove `bd bootstrap` / `bd dolt pull` / `bd dolt push` from the sweep script call
  (but keep the Jenkinsfile structure; Dockerfile/`bd` removal is Stage 10).

**Tests:**
- Delete test files for removed scripts.
- Update remaining test files to remove bd mocks.
- `make test` passes (all removed tests no longer fail; remaining tests cover GH-only behavior).

### Acceptance Criteria
- No `bd` command is called by any script in `shared/` (verified by `grep -r 'bd ' shared/`)
- `majordomo/system-prompt.md` contains no `bd` or `beads-write` references
- `sweep-stale-tasks.sh` works with GH-only logic
- `make test` passes

---

## Stage 10: Remove beads from Jenkinsfiles, Dockerfile, and `.beads/`; update docs

### Description

Remove `bd` from all Jenkinsfiles, the container image Dockerfile, and hooks. Delete `.beads/`.
Update CLAUDE.md, `docs/GETTING_AROUND.md`, `docs/WORKFLOWS.md`, and agent system prompts to
describe the GH-issues model. File the migration-complete sentinel GH issue.

**`majordomo/Jenkinsfile` changes:**
- Remove `bd bootstrap`, `bd dolt show`, `bd dolt pull`, `bd list`, `bd dolt push` calls.
- Remove the Beads Status stage entirely.
- Remove `python3 shared/check-bead-titles.py` from the step.

**`minordomo-steps/Jenkinsfile` changes:**
- Remove `bd show`, `bd list`, `bd dolt pull`, `bd dolt push` calls.
- Remove the Beads Status stage.
- Remove `BEADS_TASK_ID` parameter (keep `EPIC_KEY` and `START_STAGE_NUM`).

**`minordomo-sweep/Jenkinsfile` changes:**
- Remove `bd bootstrap`, `bd dolt pull`, `bd dolt push`.

**`shared/agent-pipeline.Jenkinsfile` changes:**
- Remove `bd list`, `bd dolt pull`, `bd dolt push` from both planning and worker paths.
- Change `BEADS_TASK_ID` parameter to `EPIC_KEY` throughout.

**`minordomo-container-builder/Dockerfile` changes:**
- Remove the `beads CLI (bd)` install block.

**`.claude/settings.json` and `shared/agent-settings.json`:**
- Remove any hooks that reference `bd`.
- Remove `bd` from allowed-commands lists if present.

**`shared/pre-bash-guard.sh` changes:**
- Remove `bd close` guard check (since `bd` is no longer in the image).

**Delete `.beads/` directory:**
```bash
git rm -r .beads/
```

**`CLAUDE.md` and docs updates:**
- Rewrite the "Beads Issue Tracker" section of CLAUDE.md to describe GH issues as the
  pipeline's task tracker.
- Update `docs/GETTING_AROUND.md` and `docs/WORKFLOWS.md` to reflect the new model.
- Update `minordomo-plan/system-prompt.md` and `minordomo-step/system-prompt.md` to remove
  beads references.

**Migration-complete sentinel issue:**
File a GH issue on `wcjordan/minordomo` with title "Remove legacy beads compatibility code" and
label it `backlog`. This signals that any remaining beads compat code can be cleaned up.

**`make test` passes.**

### Acceptance Criteria
- `grep -r '\bbd\b' shared/ Jenkinsfiles minordomo-*/Jenkinsfile .claude/ 2>/dev/null` returns no matches
- `.beads/` directory does not exist
- `bd` is not installed in the container image Dockerfile
- `CLAUDE.md` and `docs/` describe the GH-issues-only model
- `make test` passes
- A `backlog`-labeled GH issue exists for follow-up cleanup
