# Remove legacy beads compatibility code

Issue: https://github.com/wcjordan/minordomo/issues/446

Every epic is now tracked in GitHub issues. This removes the remaining beads code, its infrastructure and its docs.
See `docs/research/minordomo-remove_legacy_beads_compatibility_code-446/beads-inventory.md` for who calls what, and for
the items in the issue that #444 and #448 already finished.

## Decisions

- **Keep the `epic-key:<key>` label.** `resolve-epic-key.sh` and `setup-workspace.sh` must still honour it: epics
  migrated from beads keep their old key until they close, and other repos may have some open. Only reword the comments
  and docs, e.g. "an epic whose key was not derived from its title".
- **Keep the Jenkins planning path.** `planning_mode: jenkins` stays a documented fallback; only its empty beads
  arguments go.
- **Delete `check-pr-merged.sh`.** It only looks up PRs from beads-named branches, so nothing is left without that form.
- **Keep `check-stage-pushed.sh`** and have the sweep call it in place of its inline copy.
- **Leave the `jira-api-key` binding alone.** It is unused by the sweep but unrelated to beads.

## Notes for workers

- `shared/pre-bash-guard.sh` checks the whole text of a Bash command, including commit messages and heredocs. Until this
  epic is merged it blocks any that contain `bd close`, as well as `git push` or `git rebase`. Edit files with the Edit
  and Write tools, and write the commit message to a file outside the repo and use `git commit -F <file>`.
- `test/validate-prompts.py` fails if a prompt names a file that doesn't exist, so remove a script and its mentions in
  prompts in the same stage.
- When deleting a script, also delete its line in `docs/GETTING_AROUND.md`. Other docs wait for Stage 6.
- Delete tests that only cover beads. Where a beads test is the only one covering behaviour that stays, convert it.

## Stage 1: Delete the beads migration and unused scripts

### Description

Delete these scripts and their bats tests, where they have them:

- `shared/migrate-beads-epics.py`
- `shared/list-story-beads.sh`
- `shared/list-plan-beads.sh`
- `shared/list-impl-tasks-ready.sh`
- `shared/list-story-stage-tasks.sh`
- `shared/create-stage-beads.py`
- `shared/check-bead-titles.py`

Remove what refers to them:

- `majordomo/Jenkinsfile`: the `migrate-beads-epics.py` call and the part of the comment about it. Keep the
  `requeue-planning.sh` call. The `bd` calls stay until Stage 5.
- `majordomo/system-prompt.md`: the migration in Step 5, and `beads-ingested` in Step 3
- `shared/list-new-issues.sh`: the `beads-ingested` label and its test. `pipeline-ingested` still counts as ingested.
- `shared/check-work-needed.py`: reword "Story" to "epic" in the docstring, and rename `check_stories` to match. Its
  checks don't change. Remove the `bd` mock from `test/bats/check-work-needed.bats`.

### Acceptance Criteria

- The seven scripts and their tests are gone, and only docs that wait for Stage 6 (`CLAUDE.md`,
  `docs/agent-workflow-spec.md`) still name any of them
- `majordomo/system-prompt.md` does not mention beads
- `shared/list-new-issues.sh` skips `pipeline-ingested` issues and has no `beads-ingested` handling
- `check-work-needed.py` passes its tests with no `bd` on the `PATH`
- `make test` passes

## Stage 2: Sweep GitHub issues only

### Description

Reduce `shared/sweep-stale-tasks.sh` to its GitHub sweep, now in `_run_gh_sweep`:

- Remove all code that reads or resets beads, including the fast reset of Plan beads. `requeue-planning.sh` already
  requeues planning sessions that asked questions.
- Update the header comment. Print one summary line on every run, including when nothing was swept.
- Replace the inline check for the `Epic-Stage:` trailer with a call to `shared/check-stage-pushed.sh`. Exit 0 ticks the
  stage and releases the claim; exit 1 comments and releases it. On exit 2 (GitHub could not be read), log an error and
  leave the claim for the next sweep, so a stage is not implemented twice.
- If there is no unchecked stage, keep today's behaviour: comment and release the claim.

Also:

- `shared/check-stage-pushed.sh`: remove the `Beads-Task:` trailer. The third argument is now `<stage_num>`. Update
  `test/bats/check-stage-pushed.bats`, and the `check-stage-pushed` tests in `test/bats/finalize-epic-pr.bats`, which
  use the old trailer. Keep the coverage of whole-line matching (stage 1 must not match stage 11), 404 and 502.
- Delete `shared/check-pr-merged.sh` and `test/bats/check-pr-merged.bats`.
- `minordomo-sweep/Jenkinsfile`: remove the `.beads` and `bd` lines and the `gh auth setup-git` that only they needed,
  and fix the header comment.
- `test/bats/sweep-stale-tasks.bats`: keep the three GitHub sweep tests without their `bd` mocks, and delete the beads
  ones. Add tests for an unreadable commit list (claim kept, no comment), a failed comment (claim still released) and
  two stale issues in one run.

### Acceptance Criteria

- The sweep, its Jenkinsfile, `check-stage-pushed.sh` and their tests don't mention beads, `bd` or Dolt
- A stale claim is released with a comment; an already published stage is ticked instead; a claim under 12 hours old is
  left alone
- If the feature branch's commits can't be read, the claim is kept and an error is logged
- The sweep exits 0 even when some issues fail
- `make test` passes

## Stage 3: Set up workspaces from the GitHub issue only

### Description

- `shared/setup-workspace.sh`: always derive `REPO` and `GH_ISSUE_NUMBER` from `EPIC_KEY`, and `STAGE_NUM` from
  `START_STAGE_NUM`. Remove `BEADS_TASK_ID`, `BEADS_STORY_ID`, `BEADS_DIR` and `PARENT_ID`, the `bd` calls, and the
  fallbacks to feature and task branches named after beads. The first stage is the one where `START_STAGE_NUM` is 1.
- Keep the clear error for a missing `EPIC_KEY`, the lookup by `epic-key:` label, and resuming an existing `task/` branch.
- Keep exporting `REPO`, `EPIC_KEY`, `FEATURE_BRANCH`, `GH_ISSUE_NUMBER`, `STAGE_NUM`, `SHARED` and `AGENT_ROLE`.
- Delete `shared/get-story-key.sh` and `test/bats/get-story-key.bats`.
- `shared/agent-pipeline.Jenkinsfile`: remove the `BEADS_TASK_ID` parameter and the planning-only
  `bd dolt pull && bd dolt push` block.
- `test/bats/setup-workspace.bats`: set `EPIC_KEY` and `START_STAGE_NUM` in place of `BEADS_TASK_ID`, and remove the `bd`
  mock. Convert the tests for the first-stage merge, a later stage and an up-to-date merge. Delete the one that renames
  an old task branch.
- `test/dry-run.sh`: use an epic key such as `minordomo-test_feature-1`, and remove the `bd` mock.
- Delete the four `test/fixtures/beads-*.json` files.

### Acceptance Criteria

- `setup-workspace.sh` runs in planning and worker modes with no `bd` on the `PATH`
- The first stage merges the base branch into the feature branch; later stages don't
- An epic with a key such as `minordomo-ofr` is still found by its `epic-key:` label
- `setup-workspace.sh`, `agent-pipeline.Jenkinsfile`, `dry-run.sh` and `setup-workspace.bats` use no `BEADS_` variables,
  and `get-story-key.sh` is gone
- `make test` passes

## Stage 4: Remove beads from the needs-input and error scripts

### Description

Change the script arguments and all their callers together:

- `shared/apply-needs-input.sh <repo> <issue_number> <comment_body>`: drop the beads ID and the reset step. The order
  stays the same: label, comment, release the claim, Discord. The label and comment are still required.
- `shared/planner-error-exit.sh <repo> <gh_issue_number> <comment_body>`: drop the beads ID and the reset step. The label
  and comment stay best-effort, and an empty issue number still skips them.
- `shared/claude-stop-hook.js`: stop passing `BEADS_TASK_ID`.
- `minordomo-step/system-prompt.md` and `minordomo-plan/system-prompt.md`: remove the empty argument from each call and
  the notes explaining it.
- `CLAUDE.md`: update the usage of both scripts, since agents copy it.

Also:

- `shared/pipeline-helpers.sh`: remove `beads_task_id_by_title`, its tests, and its entry in `CLAUDE.md`. Keep
  `has_needs_input` and `extract_priority`.
- `shared/pre-bash-guard.sh`: remove the check for `bd close`. Keep the one that stops workers pushing. This is in the
  hand-written part of the file, not the generated one.
- Delete `shared/beads-write.sh`, which has no callers left.
- Update the bats tests for all of these. In the wrong-argument-count tests, include a call with the old four arguments.

### Acceptance Criteria

- Both scripts take three arguments and exit 2 for any other number
- `grep -rn 'apply-needs-input.sh\|planner-error-exit.sh'` shows no caller still passing a beads argument
- A `NEEDS_INPUT:` message in an interactive session posts the question as the comment (covered by
  `claude-stop-hook.bats`)
- `git push` is still blocked for workers and allowed for the planning agent
- `make test` passes, including `make check-safety`

## Stage 5: Remove beads from Jenkins, the image and the agent hooks

### Description

- `majordomo/Jenkinsfile`:
  - Remove the `.beads` and `bd` lines from the main stage, including the final `bd dolt pull && bd dolt push`, and
    delete the `Beads Status` stage.
  - Keep `gh auth setup-git`: Step 9 of the prompt pushes from a clone and relies on it.
  - Rename `/tmp/beads-output.txt` to `/tmp/pre-run-output.txt`. It still collects the schedule, requeue and work check
    output for the build description. Create it empty at the start, since `bd list` used to.
  - Fix the comments that mention the beads sync, and still exit with `CLAUDE_EXIT`.
- `docs/setup/claude-cloud-planner-setup.md`: remove the sentence about the `Beads Status` stage.
- `minordomo-container-builder/Dockerfile`: remove the `bd` install.
- `shared/agent-settings.json`: remove the `PreCompact` and `SessionStart` hooks, which only run `bd prime`. Keep
  `PreToolUse` and `Stop`.
- Delete `.beads/`, and the Beads / Dolt block in `.gitignore`. Keep `.env`.

### Acceptance Criteria

- No Jenkinsfile, the Dockerfile, `shared/agent-settings.json` or `.gitignore` mentions beads, `bd` or Dolt
- `.beads/` is gone
- The build description still shows why a run was skipped (schedule or no work), and any requeued issues
- `shared/agent-settings.json` is valid JSON and still has the `PreToolUse` and `Stop` hooks
- `make test` passes, including `make check-safety`

## Stage 6: Update the docs and remaining mentions

### Description

Describe only the GitHub issues model:

- `CLAUDE.md` (`AGENTS.md` is a symlink to it): remove the "Legacy beads" paragraph and the warning not to use `bd`.
  Reword the parts on epic keys and on the push guard. Use an example key without "beads" in it.
- `docs/GETTING_AROUND.md`: remove the "Legacy beads support" group, moving `check-stage-pushed.sh` to "Branches and PRs"
- `docs/WORKFLOWS.md`: reword the `epic-key:<key>` row
- `docs/agent-workflow-spec.md`: remove the mentions under State Tracking and Stale Task Sweep, and say that the sweep
  keeps a claim when it can't read the branch
- `docs/plan/interactive-step-agent-plan.md`: replace the beads resets with releasing the stage claim
- `README.md`: check for anything out of date. It has no beads mentions today.

Then clear up what is left in comments and tests:

- Comments in `resolve-epic-key.sh`, `gh-epic-key.sh`, `plan-pr-state.sh` and `setup-workspace.sh`
- Test names, sample titles and sample keys, in `gh-epic-key.bats`, `jenkins-trigger.bats`, `epic-lookup.bats`,
  `claude-stop-hook.bats` and any others the search below finds
- `test/fixtures/claude-transcript-success.jsonl` and its assertion in `report-token-usage.bats`, and
  `test/fixtures/prompt-output-errors.txt`, keeping what the tests check

Run this from the repo root to check the whole epic. It should print nothing:

```bash
git grep -niE '\bbd\b|beads?|dolt' -- . ':!docs/planning' ':!docs/research' ':!docs/suggestions'
```

### Acceptance Criteria

- The search above prints nothing
- Every script in `docs/GETTING_AROUND.md` exists, and every file in `shared/` is listed there
- The docs still explain that the `epic-key:` label sets an epic's key
- `make test` passes

## After merging (for a human)

These can't be done by a worker, and none of them blocks the stages:

1. **Before merging the epic PR**, check that `bd list` shows no open Story, Plan or Stage beads for any repo. Merging
   removes the migration, so any left behind would have to be moved by hand.
2. Rebuild the image with `majordomo-build-runner`, or wait for its weekly run. Do this only after merging: the Jenkinsfiles
   on `main` need `bd` until then.
3. Optionally delete the `beads-ingested` label from each repo, and the old beads data with
   `git push origin --delete refs/dolt/data`. Deleting the data can't be undone.
