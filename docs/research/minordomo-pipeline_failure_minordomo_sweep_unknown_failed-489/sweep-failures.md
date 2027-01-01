# Sweep failures classified as unknown/failed (#489)

The issue covers two separate problems.

## 1. The sweep's errors lose their classification (confirmed)

- `shared/file-failure-issues.py` writes `errors` in its run log as plain strings. This includes errors from `failed-runs.py`, which arrive as dicts with `step` and `kind` but are reduced to `message`.
- `shared/failed-runs.py` (`_process_job`) only accepts dict errors with `step` and `kind`. It ignores the strings and falls back to `wfapi/describe`, which also fails, giving `unknown/failed`.
- #487 fixed the same symptom for `minordomo-steps` and added wfapi warnings. It did not change the sweep's error format.
- Reproduced with a fake `jenkins-get.sh` and `gh`: a sweep that can't list Majordomo's builds is classified as `minordomo-sweep/unknown/failed`. With a dict error in the same log it becomes `minordomo-sweep/read_jenkins/jenkins_unreachable`, with the message included.
- Failures of `sweep-stale-tasks.sh` and `update-heartbeat.sh` are not in the run log at all: `run-sweep.sh` only turns them into exit 1. Setup failures (`setup-env.sh`) leave no run log.

Likely fix: emit `{step, kind, message, next}` dicts for every error, as `majordomo.py` `_make_error` does, and record the other scripts' failures in the same log. Existing tests in `test/bats/file-failure-issues.bats` and `run-sweep.bats` cover the current format.

## 2. Why the sweeps fail (timeout confirmed for 1295)

The console log for 1295 gives the only error: `could not list builds for majordomo: ... curl failed (exit 28)`. That is curl's 30s timeout. It ran commit 9eff54c, which includes #476's paged listing, so 50 builds per request is still too slow. The other jobs listed fine, and the stale sweep, filing and heartbeat all worked. 1293 failed the same way for `majordomo` and `minordomo-sweep`. 1294's log has not been seen.

Likely reason paging didn't help: Jenkins applies a `{start,end}` range with Stapler's `Range.apply`. For a `List` it calls `s.size()` before taking the sublist (read in the published stapler 1.263 source). Jenkins' `RunList` is a `List` that, from memory, counts its size by walking every build. If so, each page loads the job's entire history, whatever the page size. No Jenkinsfile in this repo sets a build discarder, so that history may be long. The server's Stapler version and `RunList` source were not checked, and no request was timed.

Reading builds one at a time by number avoids the list, so it holds up whether or not this explanation is right.

## Notes for the plan

- `last_finished` in `failed-runs.py` is really the newest finished build's start time.
- `docs/agent-workflow-spec.md` says later sweeps can match the sweep's own errors. That is untrue until problem 1 is fixed.
- The owner asked to shorten the window to 24 hours. Of the last 10 `minordomo-steps` failures listed on #474 (27 Dec to 1 Jan), most came within 24 hours of another, so that problem would still have been filed.
- A build is placed in the window by its start time. A `minordomo-steps` run that fails more than 24 hours after starting would be missed; its email is still sent.
