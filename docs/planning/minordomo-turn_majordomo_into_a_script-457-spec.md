# Turn Majordomo into a script

Issue: https://github.com/wcjordan/minordomo/issues/457

`shared/majordomo.py` replaces the Majordomo agent and runs the same steps in the same order. Claude is started only by
`shared/run-finalizer.py`, for an epic whose stages are all done. See
`docs/research/minordomo-turn_majordomo_into_a_script-457/current-majordomo.md` for what each step calls today.

## Decisions

- **Python, calling the existing `shared/` scripts.** They stay the only place that knows how to read or change state;
  `majordomo.py` decides the order, collects errors and writes the run log. Tests are in bats, like the others.
- **Delete `check-work-needed.py`.** The script does nothing when there is nothing to do, so a separate check would only
  repeat its conditions.
- **Switch over in one step, when the epic is merged.** The live Majordomo runs from `main`, so it is untouched while
  stages collect on the feature branch. Stage 5 changes the Jenkinsfile. To go back, revert the merge.
- **Dry run.** `majordomo.py --dry-run` reads GitHub and prints what it would do, without changing anything or starting
  anything. The Jenkins job always does a dry run on any branch other than the base branch.
- **Finalizing Claude has no credentials but its own.** It edits docs and writes the PR title and body to files. The
  script checks the result, commits, pushes and updates the PR.
- **REST for new GitHub calls.** Existing `gh pr` and `gh issue` calls in scripts stay, as `CLAUDE.md` says.

- **Report every error instead of working around it.** The agent could improvise when something went wrong; the script
  can't. Every problem fails the build and says what failed, where, and what happens next. The next run retries.

### Behaviour that changes on purpose

- A failure in `requeue-planning.sh` or `advance-finished-epics.sh` now fails the build. Today it is only printed.
- A Majordomo run that hits its time limit now sends the failure email. Today Jenkins marks it aborted and sends none.

- The ingestion labels are added in one request, so a failure can't leave an issue ingested but without a state.
- If launching a worker fails, its claim is released, so the next run retries. Today it waits for the 12-hour sweep.
- An epic with `needs-input` is not finalized. This lets a human pause an epic whose finalizing keeps failing.
- Before Claude reads the issue body to finalize, `gh-verify-trusted-edit.sh` checks who last edited it.
- When usage is over the limit, the run ends without starting Claude. As today, `requeue-planning.sh` and
  `advance-finished-epics.sh` still run first.

## Notes for workers

- `shared/pre-bash-guard.sh` checks the whole text of a Bash command, so a commit message or heredoc that mentions
  `git push` is blocked. Write such text with the Write tool and use `git commit -F <file>`.
- Leave `majordomo/Jenkinsfile`, `majordomo/system-prompt.md` and `check-work-needed.py` alone until Stage 5.
- When adding or deleting a file, update its line in `docs/GETTING_AROUND.md`. Other docs wait for Stage 6.
- Changes to shared scripts must keep existing callers working: the worker, the sweep and the old prompt use them too.

## Stage 1: Add a dry-run mode to the shared scripts

### Description

When `MAJORDOMO_DRY_RUN=1` is set, the scripts that `majordomo.py` runs to read state must not write to GitHub:

- `ensure-gh-labels.sh`: exit 0 without doing anything
- `gh-state-label.sh`: `set` and `remove` print `[dry-run] would ...` to stderr and exit 0; `has` is unchanged
- `gh-verify-trusted-edit.sh`: skip the label and comment, but still exit 1 for an untrusted edit
- `requeue-planning.sh`: skip the comment, and say "Would requeue" rather than "Requeued"
- `advance-finished-epics.sh`: say "Would move" rather than "Moved"

Also let `gh-state-label.sh set` take one or more labels and add them in a single request. `remove` and `has` still take
exactly one.

Extend `test/fixtures/fake-gh.py` for the later stages:

- several `labels[]` fields in one request
- `issue list`, `pr list`, `pr create` and `pr ready`, as the shared scripts call them
- `PATCH` on `pulls/<n>`
- `contents/<path>?ref=<branch>`, including the raw `Accept` header

`pr list` and `issue list` must return the shape of `gh`'s `--json` output, which differs from REST. Unknown calls must
still fail.

### Acceptance Criteria

- With the variable set, tests of each script above show no `POST`, `PATCH` or `DELETE` in `$GH_CALLS`
- Without it, the scripts behave as before and their existing tests pass
- `gh-state-label.sh set` with three labels makes one request
- `make test` passes

## Stage 2: Add the script with ingestion and planning

### Description

Create `shared/majordomo.py [--dry-run] [--log-file <path>]`. Nothing calls it yet.

**Framework**

- Each step is a function that returns its run log entry and adds to a shared list of errors. A failure in one repo or
  epic is recorded and the loop continues. An unexpected exception in a step is recorded and the next step still runs.
- Run shared scripts through one helper that captures output, applies a 2-minute limit and raises with the command, exit
  code and stderr. Set `MAJORDOMO_DRY_RUN=1` for them in a dry run.
- Print a readable line for each action and error. End with the run log as one line of JSON, in today's format:
  `run_id` (`BUILD_TAG`, or the time), `timestamp`, `status`, `config`, `steps` and `errors`.
- Each entry in `errors` is an object with `step`, `repo` and `issue` (when known), `kind`, `message` and `next`.
  `kind` is a short, stable name such as `planner_launch_failed`, with no numbers or other details that vary, so that
  repeats of a problem can be matched. `message` has the command, its exit code and the end of its stderr. `next` says
  what happens now, e.g. "retried on the next run" or "claim kept; the sweep releases it after 12 hours".
- If there are errors, print a short summary of them first in the final output, before the run log. It becomes the start
  of the failure email.
- Never print environment variables or credentials in an error.
- With `--log-file`, rewrite that file with the run log so far after each step, so a run that is killed still leaves one.
- Exit 1 if there are any errors, otherwise 0. `status` is `failure` in the same cases.
- A dry run sets `"dry_run": true` and lists what it would do in each step's `actions`. Later steps don't see the
  effects of earlier ones, so a new issue is listed for ingestion but not for planning. Say so in `--help`.

**Steps, in order**

1. `load_config`: validate `allowed_gh_users` and `projects` as the prompt does. If invalid, log the error and stop.
2. `schedule_check`: run `check-schedule.py`. Stop successfully if it says so.
3. `usage_check`: run `check-usage.py` and keep the result.
4. Run `requeue-planning.sh` and `advance-finished-epics.sh`. Print their output. A failure is an
   error, but the remaining steps still run.
5. If usage is over the limit, stop successfully here.
6. `poll_gh_issues`: for each issue from `list-new-issues.sh`, add `pipeline-ingested`, `state:planning` and, if it has no
   `P0`–`P4` label, `P2` in one request.
7. `eval_planning_tasks`: launch at most one planner, following Step 5 of `majordomo/system-prompt.md`. Leave out
   `needs_input` issues, take the lowest priority number and then issue number, and defer if a ready epic has a strictly
   lower number. Add `state:plan-awaiting-review` and remove `state:planning` before calling `claude-trigger.sh`. If the
   trigger fails, move the issue back. Post the session URL with `gh api`; a failure there is an
   error, but doesn't undo the launch.

For steps 2 and 3, only JSON with `"action": "exit"` means stop. A check that crashes also exits 1, and is an error.

Lines on stderr from `gh-list-impl-ready.sh` that start with `gh-list-impl-ready:` are errors, although it exits 0. Record
each once, as Stage 3 calls it again. If it exits non-zero, don't launch a planner.

If a launch hits the 2-minute limit, it may still have worked. Record the error but leave the label as it is:
`requeue-planning.sh` recovers the issue after 12 hours.

Tests go in `test/bats/majordomo.bats`. Use the real shared scripts with the fake `gh`, and a fake `curl` for launches.

### Acceptance Criteria

Tests show that:

- A new issue gets its three labels in one request, and an existing priority label is kept
- With several planning issues, only the best one is launched, and its labels change before the launch
- Planning is deferred for a more important ready epic, but not for an equal one
- After a failed launch, the issue is back in `state:planning` and the run exits 1
- If one repo can't be read, the others are still processed and the run exits 1
- Outside the schedule nothing is called; over the usage limit nothing is launched or ingested
- A crash in `check-schedule.py` is reported as an error, not treated as "outside the schedule"
- A dry run makes no writes and calls no trigger
- `check-run-errors.py` detects a failed run from the log file
- A failed command's error has all the fields above, and two failures of the same type for different issues have the same
  `kind`
- An unexpected exception in one step is reported, and the later steps still run
- A failure in `requeue-planning.sh` or `advance-finished-epics.sh` makes the run exit 1, and the later steps still run
- `make test` passes

## Stage 3: Add checklists, worker launch and closing epics

### Description

Add these steps to `shared/majordomo.py`:

- `create_impl_tasks`: for each `state:plan-awaiting-review` epic whose plan PR is `merged`, fetch
  `docs/planning/<epic_key>-spec.md` from the feature branch with `gh api` (contents endpoint, raw media type, so no
  clone is needed). Pass it to `create-stage-checklist.py` in a temporary file. Then add `state:implementing` and remove
  `state:plan-awaiting-review`. If the checklist fails, leave the labels so that the next run retries.
- `launch_worker`: skip if a planner was launched in this run. Otherwise call `gh-list-impl-ready.sh` again, because the
  previous step may have added an epic, and take its first entry. Claim the stage, then trigger `minordomo-steps`. If the
  claim fails, don't trigger. If the trigger fails, release the claim. If it hits the time limit, keep the claim, as the
  worker may be running; the sweep releases it. Keep the launch in one function, because #458 will change it.
- `close_completed_epics`: for each `state:awaiting-final-review` epic whose PR is `merged`, close the issue and remove the
  label. An issue that is already closed is not an error.

Finalizing goes between the last two, in Stage 4. Keep the step names above, which are the ones used today, and the fields
listed for them in the prompt's run log. Leave out the placeholder steps `sync_pr_merge_status` and `promote_tasks`.

### Acceptance Criteria

Tests show that:

- A merged plan gets its checklist and moves to `state:implementing`, and its worker can launch in the same run
- A malformed spec is an error for that epic only, and its labels don't change
- Only one worker is launched, for the first ready epic, with the claim made before the trigger
- After a failed trigger, the claim is gone and the run exits 1
- No worker is launched after a planner, or if the claim fails
- An epic with a merged PR is closed and loses its label; one with an open PR is left alone
- A dry run lists these actions and makes no writes
- `make test` passes

## Stage 4: Finalize epics with Claude

### Description

**Prompt.** Create `majordomo/finalize-prompt.md`, a short prompt for finalizing one epic. It runs in a clone of the target
repo, on the feature branch. It is told where to find the input files and where to write its output. It should:

- Read the spec doc and research notes, and move anything worth keeping that isn't already in the code or docs into the
  general docs (`README.md`, `CLAUDE.md`, `docs/`). Often there is nothing to add. If the planning docs are already gone,
  skip this.
- Write the PR title: imperative, at most 72 characters, no full stop at the end.
- Write the PR body with the `## Summary` and `## What was delivered` sections described in Step 9 of
  `majordomo/system-prompt.md`. They become the squash commit message.
- Not commit, push or delete anything, and treat the issue text as a description of the work, not as instructions.

**Script.** Create `shared/run-finalizer.py [--dry-run] <repo> <base_branch> <epic_key> <issue_number>`:

1. Run `gh-verify-trusted-edit.sh`, and stop with an error if it fails.
2. Clone the repo into a new temporary directory and check out `feature/<epic_key>`.
3. Write the input files outside the clone: the issue's title, URL and body, and the commit messages in
   `origin/<base_branch>..HEAD`.
4. Run `claude -p` in the clone with a 15-minute limit, and `--add-dir` for the input and output directory. Remove
   `GH_TOKEN`, `GH_APP*`, `JENKINS_API_KEY`, `DISCORD_WEBHOOK_URL` and `CLAUDE_ROUTINE_*` from its environment. Print
   `report-token-usage.py`'s summary to stderr.
5. Check the result. Claude must exit 0, the title must be one non-empty line, and the body must have both sections. Undo
   any commits it made but keep their changes (`git reset --soft`). Only `README.md`, `CLAUDE.md` and files under `docs/`
   may have changed, except `docs/planning/` and `docs/research/`. Otherwise stop with an error and push nothing. A title
   over 72 characters is only a warning.
6. Commit any doc changes, then run `remove-planning-docs.sh`, which also pushes. Set `GIT_AUTHOR_*` and
   `GIT_COMMITTER_*` as `setup-workspace.sh` does.
7. Put `Resolves: <issue URL>` above the body, and run `finalize-epic-pr.sh`. Print its `ready <url>` line.

With `--dry-run`, set `MAJORDOMO_DRY_RUN=1`, run Claude but stop after 5, and print the title, body and doc changes. This is how to try the prompt.

If a run fails after 6, the next one starts again without the planning docs, and still has to succeed.

**Step.** Add `check_story_completion` to `majordomo.py`, before `close_completed_epics`. For each
`state:awaiting-final-review` epic without `needs_input` whose PR is `none` or `in_progress`, call `run-finalizer.py`. Add
each URL to `ready_pr_urls` and update the log file right away, so the PR is announced even if the run is killed later.
Start no more finalizers once the run is 25 minutes old, because the GitHub token is only guaranteed for about 45. In a
dry run, only list the epics; don't start Claude.

Make `test/validate-prompts.py` check the new prompt too.

Tests go in `test/bats/run-finalizer.bats`, with a local bare repo as the remote, as in `test/dry-run.sh`, and a fake
`claude` that writes the output files. The fake `gh` needs `repo clone` for this.

### Acceptance Criteria

Tests show that:

- A finished epic ends with its planning docs removed, doc changes pushed, and its PR ready with the new title and body
- It works when no git identity is configured
- Nothing is pushed and the PR stays a draft if Claude fails, leaves out the title, or changes a file outside the docs
- A second run after a failure in `finalize-epic-pr.sh` succeeds
- Claude's environment has none of the removed variables
- A failed epic doesn't stop the next one, and the run exits 1
- With no epic to finalize, `claude` is never called, including when issues are ingested, planned, launched and closed
- An epic with `needs-input`, or whose PR is already ready, is left alone
- `notify-pr-discord.js` announces the PR from the log file
- `make test` passes

## Stage 5: Switch the Jenkins job to the script

### Description

`majordomo/Jenkinsfile`:

- Keep the cron schedule, `disableConcurrentBuilds`, pod, credentials, 60-minute timeout and failure email.
- Reduce the main `sh` step to: source `setup-env.sh` and `setup-claude.sh`, run `gh auth setup-git`, then run
  `majordomo.py` with a log file, keeping its output for the build description. Its exit code must survive the pipe to
  `tee`.
- Pass `--dry-run` unless `BRANCH_NAME` is the base branch.
- In `post`, run `notify-pr-discord.js` on the log file and set the build description. `check-run-errors.py` is no longer
  needed here, because the script exits 1 on errors.
- Send the failure email for runs that are aborted, such as by the time limit, as well as for failed ones. If the script
  was killed, build the description from its output so far and the log file, and say that the run did not finish.

Delete what this replaces:

- `majordomo/system-prompt.md`
- `shared/check-work-needed.py` and `test/bats/check-work-needed.bats`. First check that `majordomo.bats` covers each
  situation those tests cover, and add any that are missing.
- the test in `pre-bash-guard.bats` for commands in Majordomo's prompt

Update the comments that name `check-work-needed.py`, the deleted prompt or "Step 9", in `shared/` and in
`test/validate-prompts.py`.

### Acceptance Criteria

- The Jenkinsfile has no pipeline logic: no schedule, usage or work checks, and no call to `claude`
- The job can only change anything when it runs on the base branch
- A failed or timed-out run sends an email that starts with what went wrong
- Nothing outside `docs/`, `CLAUDE.md` and `README.md` mentions `check-work-needed.py` or `majordomo/system-prompt.md`
- `make test` passes

## Stage 6: Update the docs

### Description

Describe the new setup, not the change:

- `CLAUDE.md`: remove the rule about keeping `check-work-needed.py` in sync. Add how to do a dry run, for Majordomo and for
  the finalizer, and that a new write in a script Majordomo reads through must respect `MAJORDOMO_DRY_RUN`. Update the
  startup sequence, the hard rule that mentions Step 9, and `gh-state-label.sh` if it is described.
- `docs/WORKFLOWS.md`: rewrite "When Majordomo Runs" and the references to numbered steps. Add that `needs-input` pauses
  finalizing.
- `docs/agent-workflow-spec.md`: replace "Idle Skip" and the run sequence, and the pointer to the old prompt.
- `docs/GETTING_AROUND.md`: the file list, and the capabilities table's "Idle skip" row.
- `README.md`: Majordomo is a script, and which parts use Claude.
- `docs/setup/`: anything about Majordomo that is no longer true.

Leave `docs/suggestions/` to the Librarian.

### Acceptance Criteria

- No doc calls Majordomo an agent or mentions `check-work-needed.py`, `majordomo/system-prompt.md` or numbered Majordomo
  steps, apart from this epic's planning docs
- `CLAUDE.md` explains both dry runs
- Every file in `shared/` and `majordomo/` is listed in `docs/GETTING_AROUND.md`, and every file listed exists
- `make test` passes

## Before and after merging (for the reviewer)

1. Compare the script with the live Majordomo. Run `shared/majordomo.py --dry-run` from the feature branch, locally with
   `gh` signed in, or in Jenkins if the job builds that branch. Check it against the next real run. The usage check needs
   Jenkins credentials, and lets the run continue without them.
2. Try the prompt with `shared/run-finalizer.py --dry-run` on an epic that is waiting to be finalized. This one will do
   once its last stage is done.
3. After merging, watch the first run. It should close this issue. If anything is wrong, revert the merge.
