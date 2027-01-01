# Save a worker's unfinished work when claude exits non-zero

Issue: https://github.com/wcjordan/minordomo/issues/483

## Overview

When `claude` exits non-zero in a Jenkins worker, the job will save the unfinished work to a `partial/` branch, comment on the issue, and retry the stage once soon. If the stage fails again within 24 hours, the claim is kept and the sweep retries it later, as it does now. The run log will say which of these happened.

See `docs/research/minordomo-save_a_worker_s_unfinished_work_when_claude_exits_non_zero-483/findings.md`.

## Design

### When the claim is released

| Situation | Claim | Next attempt |
|---|---|---|
| No such failure of this stage in the last 24 hours | Released | Next Majordomo run |
| The stage already failed this way in the last 24 hours | Kept | After the sweep releases it (12 hours or more after it was claimed) |
| Earlier failures can't be read, or this one can't be recorded | Kept | Same |
| The issue has `needs-input` | Left as it is | After a person removes the label |

A stage that always fails gets one extra run, then runs about as often as it does today. This doesn't add `needs-input`: an exhausted usage limit also makes `claude` exit non-zero, and the pipeline should recover from that without a person. The sweep already files an issue for failures that recur.

### How failures are recorded

Each failure is a comment on the epic's issue, with readable text and then one line:

```
<!-- minordomo-worker-exit: {"epic_key": "...", "stage": 2} -->
```

Only comments by `jenkins-flipperkid[bot]` count, because anyone can comment on a public repo. The comment's `created_at` is the time of the failure.

### Rules for every stage

- Put logic in `shared/` scripts with tests, and keep the Groovy small. The worker image can't run Groovy.
- New GitHub calls use `gh api` REST endpoints.
- #474 and #458 change some of the same files. Build on whatever has merged, and keep their changes.

## Stage 1: Add a script that handles a failed claude exit

### Description

**`shared/push-partial-work.sh`:** remove a leftover `index.lock` before running git, and say so on stderr. Find it with `git rev-parse --git-path index.lock`. Without this, work is lost when `claude` is killed during a git command. It is safe because the worker's git commands have finished or died by the time this runs.

**`shared/write-worker-exit-error.sh`:** take the `next` text from an optional `WORKER_EXIT_NEXT` environment variable. The default becomes `the sweep releases the claim after 12 hours`. Use a variable rather than an argument, because #474 adds a third argument.

**`shared/handle-worker-exit.py [--manual] <report_file> <exit_code> [<claude_output_file>]`**, run from the target repo's checkout with the worker environment (`REPO`, `GH_ISSUE_NUMBER`, `EPIC_KEY`, `STAGE_NUM`, `FEATURE_BRANCH`):

1. Run `push-partial-work.sh` with a message that names the exit code. A failure is logged, and doesn't stop the next steps.
2. With `--manual`, skip to step 6. Majordomo didn't claim the epic for a manual run, so the claim isn't this job's to release.
3. Read the issue's labels. If `needs-input` is set, the worker has already reported the problem: skip to step 6.
4. Read the issue's comments from the last 24 hours, with pagination, and look for an earlier failure of the same epic and stage. Then post this failure's comment. It gives the stage, the exit code, the partial branch (or that there was nothing to save, or that saving failed), the build link if `BUILD_URL` is set, and when the stage will be retried. Never include Claude's output, because the issue may be public.
5. Release the claim if the table above says so. Do this only after the comment is posted, or the limit could be missed. Use `gh-state-label.sh remove`, since `gh-claim-stage.sh release` hides errors.
6. Add the error to the report with `write-worker-exit-error.sh`. Set `WORKER_EXIT_NEXT` to what really happened, including a failed release. Pass on `<claude_output_file>` only if that script accepts it (after #474). Also print the partial branch, so that it is in the console output.

The script always tries step 6 and always exits 0, so that a problem here can't hide the original failure. The Jenkinsfile fails the job from `claude`'s exit code. Find the other scripts through `PATH` first, as `majordomo.py` does, so that tests can mock them.

Add the new script to the tree in `docs/GETTING_AROUND.md`.

### Acceptance Criteria

- Tests use a real git remote, as `publish-stage.bats` does, and cover uncommitted changes, local commits, and nothing to save; the feature branch never changes
- A leftover `index.lock` doesn't stop the work from being saved
- Tests cover each row of the table, including a failure over 24 hours old, one of another stage, and a forged record by another user
- If the comment can't be posted, the claim is kept
- If the partial push fails, the comment and run log are still written, and the comment says the work wasn't saved
- `--manual` saves the work and writes the run log, but makes no GitHub API calls
- The run log keeps step `run_worker` and kind `claude_exit_nonzero`, and its `next` text matches what happened to the claim
- `make test` passes

## Stage 2: Use it in both worker jobs

### Description

**`minordomo-steps/Jenkinsfile`:** when `claude` exits non-zero, run `handle-worker-exit.py` in a new `sh` step. Put it in its own `withGitHubToken`, because the worker may have outlived its token, and source `resume-workspace.sh` first. Remove the call to `write-worker-exit-error.sh` from the `claude` step, so that the error is logged once. Don't assign this step's result to `overallExit`, which must stay non-zero so that the loop stops and the job fails.

**`shared/agent-pipeline.Jenkinsfile`:** do the same with `--manual`, for interactive and non-interactive runs, with `/tmp/prompt-output.txt` as the report. If #474 has added a call to `write-worker-exit-error.sh` here, replace it.

**Aborted or timed-out jobs:** in both files, catch `FlowInterruptedException` around the `claude` step, run only `push-partial-work.sh` with a new token, and throw the exception again. Jenkins allows about a minute for this, so it is best-effort: a failure is logged and never replaces the original exception. Keep the claim, so that a job someone stopped isn't started again within 30 minutes. Keep any handling of aborted runs that #474 has added.

**Messages:**

- In `publish-stage.sh`, correct the `next` texts that say `retried on the next run`. The claim is kept for these, so use `the sweep releases the claim after 12 hours`. For `worker_failed`, use `check the GitHub issue`. Remove the unused `claude_exit_nonzero` entry. Don't change when `publish-stage.sh` releases the claim.
- The sweep's comment blames a container crash. Say that the worker failed or its job stopped.

**Docs:** in `docs/WORKFLOWS.md`, describe the retry rule, and say that partial branches also hold work from a failed or stopped `claude`. Update the sweep section of `docs/agent-workflow-spec.md` if it no longer matches.

### Acceptance Criteria

- A test checks that both Jenkinsfiles call `handle-worker-exit.py`, and that only `agent-pipeline.Jenkinsfile` passes `--manual`
- A non-zero `claude` exit gives exactly one `claude_exit_nonzero` error in the report
- The job still fails after a non-zero exit, and no later stage runs
- No `next` text in `publish-stage.sh` promises a retry on the next run while the claim is kept
- `make test` passes

## Not covered

- **Lost pods.** If the whole container is killed or the pod disappears, its disk goes too. Saving that work would need regular pushes while the worker runs.
- **Continuing from a partial branch.** A retry starts the stage again. Partial branches are for reference, as now.
- **Cloud workers.** #458 handles their stopped sessions.

## Check after merging

No test here runs a real Jenkinsfile, so check on Jenkins with an epic that is being implemented:

1. Start `minordomo-steps`. Once the worker has changed some files, kill the `claude` process in the pod. Expect a `partial/` branch, a comment on the issue, no `stage-in-progress` label, and a failed build.
2. Let Majordomo start the stage again, and kill it again. Expect a second comment saying that the claim is kept, and the label still on the issue.
3. Abort a run from the Jenkins UI while the worker has changes. Expect a `partial/` branch, and the label still on the issue.

Afterwards, remove the `stage-in-progress` label by hand so that the epic can continue.
