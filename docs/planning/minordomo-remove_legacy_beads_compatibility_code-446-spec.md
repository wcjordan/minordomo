# Remove legacy beads compatibility code and the Jenkins planner

Issue: https://github.com/wcjordan/minordomo/issues/446

Every epic is now tracked in GitHub issues, and planning runs only in Claude Code cloud sessions. This removes the
remaining beads code, its infrastructure and its docs, and the unused Jenkins planner.
See `docs/research/minordomo-remove_legacy_beads_compatibility_code-446/beads-inventory.md` for who calls what, and for
the items in the issue that #444 and #448 already finished.

## Decisions

- **Keep the `epic-key:<key>` label.** `resolve-epic-key.sh` and `setup-workspace.sh` must still honour it: epics
  migrated from beads keep their old key until they close, and other repos may have some open. Only reword the comments
  and docs, e.g. "an epic whose key was not derived from its title".
- **Delete the Jenkins planner** (decided by wcjordan while reviewing this plan). Cloud sessions become the only way to
  plan, so the `planning_mode` setting goes too.
- **Don't move or rename `minordomo-plan/system-prompt-cloud.md`.** The saved prompt of every repo's routine fetches it
  from that path on `main`, so moving it would stop planning in every repo.
- **Delete `check-pr-merged.sh`.** It only looks up PRs from beads-named branches, so nothing is left without that form.
- **Keep `check-stage-pushed.sh`** and have the sweep call it in place of its inline copy.
- **Leave the `jira-api-key` binding alone.** It is unused by the sweep but unrelated to beads.

## Notes for workers

- `shared/pre-bash-guard.sh` checks the whole text of a Bash command, including commit messages and heredocs. Until this
  epic is merged it blocks any that contain `bd close`, as well as `git push` or `git rebase`. Edit files with the Edit
  and Write tools, and write the commit message to a file outside the repo and use `git commit -F <file>`.
- `test/validate-prompts.py` fails if a prompt names a file that doesn't exist, so remove a script and its mentions in
  prompts in the same stage.
- When deleting a script, also delete its line in `docs/GETTING_AROUND.md`. Unless a stage says otherwise, other docs
  wait for Stage 7.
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
  `requeue-planning.sh` call. The `bd` calls stay until Stage 6.
- `majordomo/system-prompt.md`: the migration in Step 5, and `beads-ingested` in Step 3
- `shared/list-new-issues.sh`: the `beads-ingested` label and its test. `pipeline-ingested` still counts as ingested.
- `shared/check-work-needed.py`: reword "Story" to "epic" in the docstring, and rename `check_stories` to match. Its
  checks don't change. Remove the `bd` mock from `test/bats/check-work-needed.bats`.

### Acceptance Criteria

- The seven scripts and their tests are gone, and only docs that wait for Stage 7 (`CLAUDE.md`,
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

## Stage 3: Delete the Jenkins planner

### Description

Delete these files, and the bats tests of the two scripts:

- `minordomo-plan/Jenkinsfile`
- `minordomo-plan/system-prompt.md`. Keep `minordomo-plan/system-prompt-cloud.md` where it is.
- `shared/planner-error-exit.sh`, which only that prompt calls
- `shared/post-gh-issue-comment.sh`, which only `planner-error-exit.sh` calls

Remove what refers to them:

- `shared/agent-pipeline.Jenkinsfile`: make it worker-only. Remove `AGENT_MODE` and its planning branches, including the
  `bd dolt pull && bd dolt push` block. Keep both worker paths, interactive and not.
- `minordomo-step/Jenkinsfile`: stop setting `AGENT_MODE`.
- `majordomo/system-prompt.md`, Step 5: always launch with `shared/claude-trigger.sh`. Keep posting the session URL, and
  keep moving the issue back to `state:planning` if the trigger fails.
- `shared/config.yaml`: remove `planning_mode` and its comment.
- `test/validate-prompts.py`: remove `minordomo-plan` from the valid job names, but keep checking the cloud prompt.
- `test/bats/jenkins-trigger.bats`: use a worker job in the tests that trigger `minordomo-plan`.
- `CLAUDE.md`: remove the `planner-error-exit.sh` entry and the `minordomo-plan` trigger example.

The planning mode of `setup-workspace.sh` goes in Stage 4.

### Acceptance Criteria

- `minordomo-plan/` contains only `system-prompt-cloud.md`
- `AGENT_MODE`, `planner-error-exit.sh` and `post-gh-issue-comment.sh` are not mentioned outside `docs/`
- Majordomo's prompt has one way to launch planning, and still undoes the label change if that fails
- `planning_mode` is only mentioned in docs that wait for Stage 7
- `make test` passes

## Stage 4: Set up worker workspaces from the GitHub issue only

### Description

Only workers use `shared/setup-workspace.sh` now. Cloud planning sessions create their own branches.

- `shared/setup-workspace.sh`:
  - Remove the planning mode and the mode argument, including the code that creates feature and task branches.
  - Always derive `REPO` and `GH_ISSUE_NUMBER` from `EPIC_KEY`, and `STAGE_NUM` from `START_STAGE_NUM`. The first stage is
    the one where `START_STAGE_NUM` is 1.
  - Remove `BEADS_TASK_ID`, `BEADS_STORY_ID`, `BEADS_DIR` and `PARENT_ID`, the `bd` calls, and the fallback to feature
    branches named after beads.
  - Keep the clear error for a missing `EPIC_KEY` and the lookup by `epic-key:` label.
  - Keep exporting `REPO`, `EPIC_KEY`, `FEATURE_BRANCH`, `GH_ISSUE_NUMBER`, `STAGE_NUM` and `SHARED`. Always export
    `AGENT_ROLE=worker`: `pre-bash-guard.sh` needs it to stop workers pushing.
- `shared/bootstrap.sh`: remove the mode argument, and update its callers, `minordomo-steps/Jenkinsfile` and
  `shared/agent-pipeline.Jenkinsfile`.
- `shared/agent-pipeline.Jenkinsfile`: remove the `BEADS_TASK_ID` parameter.
- Delete `shared/get-story-key.sh` and `test/bats/get-story-key.bats`.
- `test/bats/setup-workspace.bats`: set `EPIC_KEY` and `START_STAGE_NUM` in place of `BEADS_TASK_ID`, and remove the `bd`
  mock. Delete the tests of planning branches. Convert the rest, including those for exports, the issue number, the
  `epic-key:` label and a key with no issue, which run in planning mode today.
- `test/dry-run.sh`: use an epic key such as `minordomo-test_feature-1` and remove the `bd` mock. Create the feature branch
  in the test remote, and check that setup ends on it.
- Delete the four `test/fixtures/beads-*.json` files.

### Acceptance Criteria

- `setup-workspace.sh` and `bootstrap.sh` take no arguments and run with no `bd` on the `PATH`
- A test checks that `AGENT_ROLE` is exported as `worker`
- The first stage merges the base branch into the feature branch; later stages don't
- An epic with a key such as `minordomo-ofr` is still found by its `epic-key:` label
- `setup-workspace.sh`, `agent-pipeline.Jenkinsfile`, `dry-run.sh` and `setup-workspace.bats` use no `BEADS_` variables,
  and `get-story-key.sh` is gone
- `make test` passes

## Stage 5: Remove beads from the needs-input script and helpers

### Description

Change the arguments of `apply-needs-input.sh` and all its callers together:

- `shared/apply-needs-input.sh <repo> <issue_number> <comment_body>`: drop the beads ID and the reset step. The order
  stays the same: label, comment, release the claim, Discord. The label and comment are still required.
- `shared/claude-stop-hook.js`: stop passing `BEADS_TASK_ID`.
- `minordomo-step/system-prompt.md`: remove the empty argument from the call.
- `CLAUDE.md`: update the usage, since agents copy it.

Also:

- `shared/pipeline-helpers.sh`: remove `beads_task_id_by_title`, its tests, and its entry in `CLAUDE.md`. Keep
  `has_needs_input` and `extract_priority`.
- `shared/pre-bash-guard.sh`: remove the check for `bd close`. Keep the one that stops workers pushing. This is in the
  hand-written part of the file, not the generated one.
- Delete `shared/beads-write.sh`, which has no callers left.
- Update the bats tests for all of these. In the wrong-argument-count test, include a call with the old four arguments.
  In `pre-bash-guard.bats`, replace the `AGENT_ROLE=planning` cases with an unset role, which must still allow `git push`.

### Acceptance Criteria

- `apply-needs-input.sh` takes three arguments and exits 2 for any other number
- `grep -rn 'apply-needs-input.sh'` shows no caller still passing a beads argument
- A `NEEDS_INPUT:` message in an interactive session posts the question as the comment (covered by
  `claude-stop-hook.bats`)
- `git push` is still blocked for workers and allowed when `AGENT_ROLE` is unset
- `make test` passes, including `make check-safety`

## Stage 6: Remove beads from Jenkins, the image and the agent hooks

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

## Stage 7: Update the docs and remaining mentions

### Description

Describe only the GitHub issues model, with cloud sessions as the only planner:

- `CLAUDE.md` (`AGENTS.md` is a symlink to it): remove the "Legacy beads" paragraph and the warning not to use `bd`.
  Reword the parts on epic keys and on the push guard. Use an example key without "beads" in it. Under Cloud Session
  Constraints and Agent Startup Sequence, drop the Jenkins planner and the `bootstrap.sh` and `setup-workspace.sh` modes.
- `docs/GETTING_AROUND.md`: remove the "Legacy beads support" group, moving `check-stage-pushed.sh` to "Branches and PRs".
  Drop the Jenkins planner and `planning_mode`.
- `docs/WORKFLOWS.md`: reword the `epic-key:<key>` row
- `docs/agent-workflow-spec.md`: remove the mentions under State Tracking and Stale Task Sweep, and say that the sweep
  keeps a claim when it can't read the branch. Planning is always a cloud session.
- `docs/plan/interactive-step-agent-plan.md`: replace the beads resets with releasing the stage claim, and remove what it says
  about `minordomo-plan`
- `README.md`: remove the `minordomo-plan` job, `planning_mode` and the Jenkins option for the planning agent
- `docs/setup/claude-cloud-planner-setup.md`: cloud planning is now the only mode. Replace Step 5, the rollback
  instructions and "Partial Rollout" with a note that a repo needs its routine and credentials before it is added to
  `projects`.
- `docs/setup/discord-webhook-setup.md`: remove the case where `planning_mode` is `jenkins`

Then clear up what is left in comments and tests:

- Comments in `resolve-epic-key.sh`, `gh-epic-key.sh`, `plan-pr-state.sh` and `setup-workspace.sh`
- Test names, sample titles and sample keys, in `gh-epic-key.bats`, `jenkins-trigger.bats`, `epic-lookup.bats`,
  `claude-stop-hook.bats` and any others the search below finds
- `test/fixtures/claude-transcript-success.jsonl` and its assertion in `report-token-usage.bats`, and
  `test/fixtures/prompt-output-errors.txt`, keeping what the tests check

Run these from the repo root to check the whole epic. They should print nothing:

```bash
git grep -niE '\bbd\b|beads?|dolt' -- . ':!docs/planning' ':!docs/research' ':!docs/suggestions'
git grep -nE 'planning_mode|AGENT_MODE|planner-error-exit|minordomo-plan/(Jenkinsfile|system-prompt\.md)' -- . ':!docs/planning' ':!docs/research'
```

### Acceptance Criteria

- Both searches above print nothing
- Every script in `docs/GETTING_AROUND.md` exists, and every file in `shared/` is listed there
- The docs still explain that the `epic-key:` label sets an epic's key
- `make test` passes

## After merging (for a human)

These can't be done by a worker, and none of them blocks the stages:

1. Delete the `minordomo-plan` job in Jenkins. Do this only after merging the epic PR.
2. Rebuild the image with `majordomo-build-runner`, or wait for its weekly run. Do this only after merging: the Jenkinsfiles
   on `main` need `bd` until then.
3. Optionally delete the `beads-ingested` label from each repo, and the old beads data with
   `git push origin --delete refs/dolt/data`. Deleting the data can't be undone.
