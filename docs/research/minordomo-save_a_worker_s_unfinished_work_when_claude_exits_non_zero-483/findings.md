# Findings: unfinished work lost when claude exits non-zero

## Today

- `minordomo-steps/Jenkinsfile` and `shared/agent-pipeline.Jenkinsfile` run `publish-stage.sh` only if `claude` exits 0. That script is the only job-side caller of `push-partial-work.sh`, so on a non-zero exit nothing is saved.
- `write-worker-exit-error.sh` (called only by `minordomo-steps`) logs `next: retried on the next run`. Nothing releases the claim, and `gh-list-impl-ready.sh` skips claimed epics, so the retry really waits for `sweep-stale-tasks.sh`: claims over 12 hours old, checked every 4 hours.
- `publish-stage.sh` keeps the claim on failure on purpose, to avoid relaunching every 30 minutes, but most of its `next` texts also say `retried on the next run`.
- When the worker itself reports a failure, it saves its work, adds `needs-input` and releases the claim. Claude then exits 0, so that path is separate. `claude` can still fail after the worker did this.
- `minordomo-step` is only run by hand. Majordomo doesn't claim the epic for it.

## Saving the work

- After a push, the local `origin/<feature>` ref moves too, so `origin/<feature>..HEAD` in `push-partial-work.sh` holds only the failed stage, even late in a multi-stage run.
- If `claude` is killed during a git command, `.git/index.lock` stays behind and `push-partial-work.sh` fails with exit 128. Reproduced with a temporary repo; removing the lock fixes it.
- The GitHub token bound for the `claude` step may have expired, so saving needs a new `withGitHubToken` step, like publishing.
- If the pod is lost, its disk is lost too. Nothing in the job can save that work.

## Limiting retries

- Nothing records attempts today. A `partial/` branch can't be the record, because there is none if the worker had changed nothing.
- #458 uses issue comments by `jenkins-flipperkid[bot]` with a hidden JSON marker as records. Anyone can comment on a public repo, so the author must be checked.
- `check-usage.py` doesn't work (#396), so an exhausted usage limit makes every worker exit non-zero until it resets. Asking a person after N failures would need one to unblock each affected epic. Falling back to the 12-hour sweep recovers by itself.

## Overlap with other epics

- #474 (planned, not merged) edits both Jenkinsfiles, adds an optional third argument (claude's output file) to `write-worker-exit-error.sh`, and handles aborted runs. Its spec leaves this problem to #483.
- #458 (in progress) changed the second half of `publish-stage.sh`, not the `next_map` table. Its cloud workers have their own handling of stopped sessions and don't use these Jenkinsfiles.
