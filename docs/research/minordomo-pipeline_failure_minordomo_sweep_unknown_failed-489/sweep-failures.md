# Sweep failures classified as unknown/failed (#489)

The issue covers two separate problems.

## 1. The sweep's errors lose their classification (confirmed)

- `shared/file-failure-issues.py` writes `errors` in its run log as plain strings. This includes errors from `failed-runs.py`, which arrive as dicts with `step` and `kind` but are reduced to `message`.
- `shared/failed-runs.py` (`_process_job`) only accepts dict errors with `step` and `kind`. It ignores the strings and falls back to `wfapi/describe`, which also fails, giving `unknown/failed`.
- #487 fixed the same symptom for `minordomo-steps` and added wfapi warnings. It did not change the sweep's error format.
- Reproduced with a fake `jenkins-get.sh` and `gh`: a sweep that can't list Majordomo's builds is classified as `minordomo-sweep/unknown/failed`. With a dict error in the same log it becomes `minordomo-sweep/read_jenkins/jenkins_unreachable`, with the message included.
- Failures of `sweep-stale-tasks.sh` and `update-heartbeat.sh` are not in the run log at all: `run-sweep.sh` only turns them into exit 1. Setup failures (`setup-env.sh`) leave no run log.

Likely fix: emit `{step, kind, message, next}` dicts for every error, as `majordomo.py` `_make_error` does, and record the other scripts' failures in the same log. Existing tests in `test/bats/file-failure-issues.bats` and `run-sweep.bats` cover the current format.

## 2. Why the sweeps fail (not confirmed)

| Run | Start (UTC) | Known |
|---|---|---|
| 1293 | 04:43 | Could not list builds for `majordomo` and `minordomo-sweep` (from PR #476) |
| 1294 | 08:43 | Failed after #476 (paged listing) merged at 05:05 |
| 1295 | 12:43 | Failed, but listed `minordomo-sweep` builds and wrote to GitHub: it filed #489, updated #474 |
| 1296 | 16:43 | Updated #489 and the heartbeat; result unknown |

What the evidence suggests for 1295:

- Filing worked and the heartbeat is being written, so those steps are unlikely causes.
- A stale Majordomo (over 3h) is unlikely: it was changing labels at 12:05.
- The main remaining candidate is listing `majordomo` builds. It runs every 30 minutes, so a 7-day window is about 336 builds, or 7 pages of 50. `minordomo-sweep` has about 42, so one page. Each request has a 30s curl limit and no retry, and one failed page fails the whole job's listing.

This is inference. The Jenkins host is blocked from cloud sessions, so the run logs could not be read. The run log is in the build description, the console and the failure email. Since #476, curl failures include curl's exit code (28 is a timeout).

## Notes for the plan

- `last_finished` in `failed-runs.py` is really the newest finished build's start time.
- `docs/agent-workflow-spec.md` says later sweeps can match the sweep's own errors. That is untrue until problem 1 is fixed.
