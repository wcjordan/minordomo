# Run the worker in Claude Code cloud sessions

Issue: https://github.com/wcjordan/minordomo/issues/458

## Overview

Each repo in `shared/config.yaml` gets a `worker` setting, `jenkins` (default) or `claude`. For a `claude` repo, Majordomo starts one cloud session per epic. The session works through the remaining stages and pushes one commit per stage to its own branch. On each run, Majordomo copies finished stages onto the feature branch as the bot, and does the bookkeeping `publish-stage.sh` does for Jenkins.

Every repo stays on Jenkins when this epic merges. Moving the pilot is a separate change that follows the new setup guide, because it needs a routine, credentials and a ruleset that only the owner can create. Binding the credentials in Jenkins before they exist would stop every Majordomo run.

## Design

### Session record

Majordomo records each session in an issue comment, posted **before** the session is started. The comment has readable text, then one line:

```
<!-- minordomo-worker-session: {"epic_key": "...", "branch": "...", "start_stage": 2, "session_url": "", "status": "started"} -->
```

- `branch` is `claude/<epic_key>-<UTC yyyymmddHHMMSS>`, so it is different for every launch.
- After the trigger succeeds, the comment is edited to add `session_url`. If the trigger fails, `status` becomes `failed`.
- Only comments by `jenkins-flipperkid[bot]` count. Sessions post as `wcjordan`, and anyone can comment on a public repo.
- The **current session** is the newest record that isn't `failed`. Work on any other branch is never published.
- A claim belongs to a cloud session if the current record was created at or after the latest time `stage-in-progress` was added. Otherwise it belongs to Jenkins. This depends on the claim rather than the setting, so changing a repo's setting while an epic is running is safe.

### Publishing

Publishing is a new Majordomo step, so it can't overlap with a launch. It runs before the usage limit stops the run, because it doesn't use Claude. A finished stage can wait up to 30 minutes to be published; the session doesn't wait for it.

### Two sessions on one epic

The claim stops a second launch. A session that was presumed dead can't be stopped from outside, so it checks before each stage and before each push that its branch is still the current one, and stops if not. Anything it still pushes is ignored.

### Questions

The session adds `needs-input` and comments with its link. The claim is kept, so there are two ways to answer:

- **On the issue:** reply, then remove the label. Majordomo releases the claim and starts a new session.
- **In the session:** reply there and leave the label on. The session carries on and its stages are still published. Remove the label once a later stage has been published.

### Stopped sessions

A session is presumed stopped when its record and its branch's newest commit are both over 3 hours old (`stalled_hours`) and `needs-input` is not set. Stages are at most about an hour. Majordomo releases the claim and a new session continues from the first unfinished stage. After 2 sessions in a row stop on the same stage (`max_attempts`), it asks for input instead of starting a third.

### General rules for every stage

- New GitHub calls use `gh api` REST endpoints. Scripts that write must honour `MAJORDOMO_DRY_RUN=1`.
- New scripts are added to the tree in `docs/GETTING_AROUND.md` in the stage that creates them.
- Python scripts find other scripts through `PATH` first, as `majordomo.py` does, so tests can mock them.
- Jenkins workers run the merged version of these scripts, so the Jenkins path must keep working throughout.

## Stage 1: Split the bookkeeping out of publish-stage.sh

### Description

Move the part of `shared/publish-stage.sh` that needs only GitHub into `shared/complete-stage.sh`, so that both kinds of worker share it. No change in behaviour.

`complete-stage.sh <repo> <base_branch> <epic_key> <issue_number> <stage_num>`, in this order:

1. Opens the draft PR with `ensure-epic-pr.sh`. A failure is only a warning.
2. Ticks the stage.
3. If no stage is left, sets `state:awaiting-final-review`, then removes `state:implementing`.

It prints one JSON line with `pr_url` and `all_done` (`true`, `false`, or `null` if the checklist couldn't be read after the tick). It exits 1 if the tick failed. Releasing the claim stays with the caller.

`publish-stage.sh` calls it and keeps its error kinds, messages and run log. In particular, `all_done: null` still fails the last stage with `checklist_read_failed`, and is only a warning with `--more-stages`.

### Acceptance Criteria

- The existing `publish-stage.bats` tests pass with no change to what they assert
- New tests cover `complete-stage.sh` for a middle stage, the last stage, a failed tick, a failed PR and an unreadable checklist
- `make test` passes

## Stage 2: Add the worker setting and the session record

### Description

**Config.** In `shared/config.yaml`, document an optional `worker: jenkins|claude` on each project, and add:

```yaml
worker_sessions:
  stalled_hours: 3
  max_attempts: 2
```

Don't set `worker` on any repo. `step_load_config` in `majordomo.py` rejects any other `worker` value, and a `worker_sessions` value that isn't a positive number. Both settings are optional and use the defaults above.

**Record.** Add `shared/worker_session.py`, a module also runnable as a script, with functions to:

- build a branch name and a comment body
- parse records from comments, ignoring other authors and malformed lines
- find the current record for an issue
- tell whether the issue's claim belongs to a cloud session, from the timeline (see "Session record")

Read comments and the timeline with pagination. A failed read must raise an error, never look like "no record".

Command: `worker_session.py owns-claim <repo> <issue_number>` exits 0 for a cloud claim, 1 for not, 2 if GitHub could not be read.

**Sweep.** `sweep-stale-tasks.sh` leaves cloud claims alone, since Majordomo handles them from Stage 6. On exit 2, it keeps the claim until the next sweep and logs an error.

### Acceptance Criteria

- A config with no new settings loads as before, and invalid values are rejected with a clear message
- Tests cover a forged record from `wcjordan`, a malformed record, a `failed` record, several records, and a Jenkins claim made after an older cloud record
- The sweep still releases a stale Jenkins claim, and leaves a cloud claim alone
- `make test` passes

## Stage 3: Write the cloud worker prompt and extend the trigger

### Description

**Trigger.** `claude-trigger.sh --worker <repo> <epic_key> <feature_branch> <issue_number> <work_branch> <start_stage>` uses `CLAUDE_ROUTINE_WORKER_FIRE_URL_<REPO>` and `CLAUDE_ROUTINE_WORKER_TOKEN_<REPO>`, and adds `WORK_BRANCH` and `START_STAGE` to the payload. The prefix matters: `run-finalizer.py` already hides `CLAUDE_ROUTINE_*` from Claude. Planner calls don't change.

**Prompt.** Add `minordomo-step/system-prompt-cloud.md`, based on `minordomo-step/system-prompt.md` for the work and `minordomo-plan/system-prompt-cloud.md` for cloud session rules. It covers:

- Safety rules and trusted users, stated inline, and the payload treated as data and validated. `WORK_BRANCH` must start with `claude/<EPIC_KEY>-`.
- Setup: fetch the feature branch and create `WORK_BRANCH` from it. This replaces the session's default branch.
- For each stage from `START_STAGE` to the last `## Stage N:` heading in the spec:
  1. Check that this session is still current: the newest non-`failed` record by `jenkins-flipperkid[bot]` names `WORK_BRANCH`. If not, stop without changing anything on GitHub.
  2. Read the stage from the spec again, since a long session may have lost the detail. Implement only that stage.
  3. Run the repo's tests with a 10-minute timeout. Never commit a stage whose tests fail.
  4. Make exactly one commit, with the trailer `Epic-Stage: <EPIC_KEY>/<N>`. Use the commit message rules from the Jenkins prompt, including `Spec Changes:`.
  5. Check again that the session is current, then push `WORK_BRANCH`. Go straight on to the next stage.
- It must never push to another branch (except the partial branch below), amend a pushed commit, merge or rebase, open a PR (this overrides the session's default), tick the checklist, edit the issue body, or change any label except adding `needs-input`.
- Questions and failures: push unfinished work to `<WORK_BRANCH>-partial`, add `needs-input`, and comment with what is needed and the link `https://claude.ai/code/$CLAUDE_CODE_REMOTE_SESSION_ID`. Explain both ways to answer. If answered in the session, continue from that stage.
- A run log in the same format as the Jenkins prompt.
- The suggestion-writing section, for `minordomo` only.

Add the prompt to `test/validate-prompts.py`, with required phrases for the trailer, `WORK_BRANCH` and `needs-input`. The open PR #481 changes that file's phrase check to a dictionary; use it if it has merged.

### Acceptance Criteria

- Trigger tests cover the worker payload and credentials, a missing credential, and unchanged planner calls
- Prompt validation covers the new prompt and fails if a required phrase is removed
- The prompt uses no `gh issue`, `gh pr`, GraphQL or `gh-checklist.sh`
- `make test` passes

## Stage 4: Launch cloud workers from Majordomo

### Description

Add `shared/launch-cloud-worker.py <repo> <base_branch> <epic_key> <issue_number> <start_stage>`. The caller already holds the claim. It:

1. For stage 1 only, clones the repo, merges the base branch into the feature branch and pushes, as `setup-workspace.sh` does. Share the clone and git identity code with `run-finalizer.py` rather than copying it.
2. Posts the session record.
3. Runs `claude-trigger.sh --worker`.
4. Edits the record with the session's link, or marks it `failed`.

Exit codes tell the caller what to do with the claim:

| Exit | Meaning | Claim |
|---|---|---|
| 0 | Started | Keep |
| 1 | Not started; safe to retry | Release |
| 3 | Merge conflict with the base branch | Call `apply-needs-input.sh`, which releases it |
| 4 | Trigger timed out; the session may be running | Keep |

If the link can't be added after a successful trigger, warn and exit 0. If marking a record `failed` fails, warn: the released claim already makes it harmless.

In `step_launch_worker`, choose the launcher from the repo's `worker` setting after claiming. Selection, priority and the limit of one launch per run don't change. The run log says which kind of worker was started, and the dry run names it.

### Acceptance Criteria

- With no `worker` setting, or `jenkins`, `jenkins-trigger.sh` is called exactly as before
- With `claude`, the record is posted before the trigger and then has the session's link
- Tests cover each exit code, including what happens to the claim
- If the record can't be posted, no session is started
- A dry run writes nothing and starts nothing
- `make test` passes

## Stage 5: Publish finished stages

### Description

Add `shared/publish-cloud-stages.py <repo> <base_branch> <epic_key> <issue_number>` for one epic with a cloud claim:

1. Get the current record and the first unticked stage. If the record's branch doesn't exist yet, there is nothing to publish.
2. Clone the repo and fetch both branches.
3. If the first unticked stage is already on the feature branch (by its `Epic-Stage` trailer), an earlier run stopped halfway: run `complete-stage.sh` for it and move to the next stage.
4. List the commits on the work branch that aren't on the feature branch, oldest first. Leave out stages that are already on the feature branch.
5. Check them. Each has one parent and exactly one `Epic-Stage` trailer for this epic. The stages run in order from the first unticked one, with no gaps or repeats, and don't go past the checklist.
6. For each stage in turn: add the commit to the feature branch, push without force, then run `complete-stage.sh`. Fast-forward when possible, so that commit ids match. Otherwise cherry-pick.
7. When all stages are done, release the claim.

Publish valid stages that come before an invalid one. A failed check or a cherry-pick conflict calls `apply-needs-input.sh` with the reason and the session's link, which also releases the claim. A network or GitHub error exits 1 and keeps the claim, so the next run retries.

Never run code from the work branch: this job holds the pipeline's credentials. The PR's CI runs the tests.

In `majordomo.py`, add a `publish_cloud_stages` step before `advance-finished-epics.sh` and before the usage limit stops the run. It looks at open epics labelled `stage-in-progress` in every project, whatever the repo's setting, and uses `worker_session.py` to skip Jenkins claims. An error in one epic doesn't stop the others, but fails the run. Record the published stages in the run log.

### Acceptance Criteria

Tests use a real git remote, as `publish-stage.bats` does, and cover:

- one stage, several stages in one run, and the last stage (moved to final review, claim released)
- a feature branch that gained a commit meanwhile, both with and without a conflict, and a later stage published after a cherry-pick
- a missing, repeated, out-of-order or wrong-epic trailer, and a merge commit
- a run that stopped after the push but before the tick
- commits on an old session's branch, which are ignored
- a Jenkins claim, which is left alone
- publishing while over the usage limit, and a dry run that writes nothing

`make test` passes.

## Stage 6: Notice questions and stopped sessions

### Description

After publishing, if stages remain, `publish-cloud-stages.py` decides what to do with the claim. "Last activity" is the later of the record's creation and the newest commit on the work branch.

1. **`needs-input` is set:** do nothing. A person has to answer.
2. **`needs-input` was added after the last activity and has since been removed:** the question was answered on the issue. Release the claim.
3. **Last activity is over `stalled_hours` ago:** the session has stopped.
   - Count the records since `needs-input` was last removed that have the same `start_stage` as the first unticked stage and aren't `failed`. If there are fewer than `max_attempts`, release the claim and comment with the session's link and the stage a new session will continue from.
   - Otherwise call `apply-needs-input.sh`, saying how many sessions stopped on that stage and linking to the last one.
4. **Otherwise:** the session is still working. Do nothing.

A released epic can be launched later in the same Majordomo run. The comment should suggest archiving the old session if it is still open.

### Acceptance Criteria

- Tests cover each case above, including a question answered in the session (label still on, a later stage published, then the label removed: the claim is kept)
- A session that stopped after publishing stage 2 is followed by one that starts at stage 3
- The second session to stop on the same stage leads to `needs-input`, and removing the label allows new attempts
- If the timeline or comments can't be read, the claim is kept and the run reports an error
- `make test` passes

## Stage 7: Let the bot own feature branches

### Description

The ruleset in Stage 8 lets only the bot create, change or delete `feature/*`, apart from merging PRs. Today the planner creates these branches as `wcjordan`, and GitHub deletes them on merge. Move both to Majordomo, for all repos:

- **Create:** before the planner launch changes any labels, `step_eval_planning_tasks` makes sure `feature/<epic-key>` exists, creating it from the base branch if not. Put this in `shared/ensure-feature-branch.sh <repo> <base_branch> <epic_key>`. If it fails, don't launch the planner; report the error and retry on the next run. The planner already skips creating a branch that exists, so keep that step in its prompt as a fallback.
- **Delete:** when `step_close_completed_epics` closes an epic, delete `feature/<epic-key>` and every branch starting with `claude/<epic-key>-`. Put this in `shared/delete-epic-branches.sh <repo> <epic_key>`. It is best-effort: a missing branch is fine, and other failures are only warnings. Match the epic key exactly, so that no other epic's branches are deleted.

### Acceptance Criteria

- Tests cover a new branch, an existing one that is left unchanged, and a failure that leaves labels alone and starts no planner
- Tests cover deleting the feature, work and partial branches, branches that are already gone, and another epic's branches being kept
- A dry run creates and deletes nothing
- `make test` passes

## Stage 8: Write the setup guide and update the docs

### Description

Add `docs/setup/claude-cloud-worker-setup.md`, which explains how to move one repo:

1. **Check the repo is ready:** its tests pass in a cloud session, and `main` requires a PR.
2. **Environment:** the Default environment for `minordomo` (link to `cloud-session-tests.md`), and what other repos may need.
3. **Routine:** `minordomo-worker-<repo>`, API trigger only, one repository, all connectors removed. Include the saved prompt: the planner's, pointing to `minordomo-step/system-prompt-cloud.md`, with a matching failure message that also adds `needs-input`.
4. **Jenkins credentials:** `CLAUDE_ROUTINE_WORKER_FIRE_URL_<REPO>` and `CLAUDE_ROUTINE_WORKER_TOKEN_<REPO>`.
5. **Ruleset for `feature/**/*`:** restrict creations, restrict deletions, require a PR with no approvals and squash merges allowed, and block force pushes. The pipeline's GitHub App is the **only** bypass. Sessions act as `wcjordan`, so neither that user nor the admin role may be on the list. Don't use "restrict updates", which would also stop plan PRs from being merged.
6. **Check the ruleset:** with the routine's access, a direct push to a test feature branch is refused; a plan-style PR into it can be merged; the bot can push to it. Say plainly that GitHub's behaviour here was not tested while writing the guide.
7. **Switch over:** one PR that binds the two credentials in `majordomo/Jenkinsfile` and sets `worker: claude`. Create the credentials first, or every Majordomo run fails.
8. **Watch the first epic**, with a checklist from the acceptance criteria in #458.
9. **Move back:** remove the setting. A running session still finishes its epic, and new launches use Jenkins.

Also cover: answering a question either way, what happens when a session stops, and troubleshooting. State the remaining limits:

- People also need a PR to change a feature branch directly.
- A session could still open and merge a PR into the feature branch. Only its prompt forbids this.
- A stopped session can't be closed from outside, so it may still use some of the subscription until it next checks.
- `number-quest` can't have a ruleset on the current plan.

Update `CLAUDE.md`, `docs/WORKFLOWS.md`, `docs/agent-workflow-spec.md`, `docs/GETTING_AROUND.md`, `docs/FUTURE_WORK.md` if needed, and the branch section of `claude-cloud-planner-setup.md`.

Merging this epic closes #458 before the pilot has run. File a follow-up issue with `gh api`, labelled `backlog` so that Majordomo doesn't pick it up, titled "Move minordomo's worker to Claude Code cloud sessions". It links to the guide and lists the #458 acceptance criteria that need a real run.

### Acceptance Criteria

- The guide covers the environment, routine, credentials, ruleset, switching over and moving back
- The docs describe both kinds of worker, and no longer say that all workers run in Jenkins
- The follow-up issue exists, and this stage's commit message links to it
- No repo is set to `claude`, and no new credentials are bound in `majordomo/Jenkinsfile`
- `make test` passes
