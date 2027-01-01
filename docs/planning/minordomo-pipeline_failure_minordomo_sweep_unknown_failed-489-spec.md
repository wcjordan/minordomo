# Fix recurring minordomo-sweep failures (#489)

## Problem

1. **The sweep fails** because listing `majordomo` builds times out. Run 1295 reports curl exit 28 (the 30s limit), even with the 50-build pages added in #476. Jenkins probably walks the job's whole history to serve any range of `allBuilds`, so smaller pages would not help.
2. **The failure is filed as `unknown/failed`** because `file-failure-issues.py` writes its errors as strings, while `failed-runs.py` only reads errors that are dicts with `step` and `kind`.

See `docs/research/minordomo-pipeline_failure_minordomo_sweep_unknown_failed-489/sweep-failures.md`.

## Approach

Stop asking Jenkins for lists of builds. Get the newest build number, then read builds one at a time by number until past the window. Each request loads one build, so its cost does not depend on the length of the history. Raising the timeout was rejected because the cost would keep growing with the history.

Shorten the window from 7 days to 24 hours, as the owner suggested. The sweep runs every 4 hours, so each failure is still seen by several sweeps, and Majordomo needs about 48 requests instead of 336. The cost is that `min_runs: 2` now means two failures within 24 hours, so a problem that recurs less often is no longer filed. The failure email still reports every run.

Releasing stale claims needs no change: `sweep-stale-tasks.sh` already uses the age of the GitHub label (over 12 hours) and never calls Jenkins.

An unreadable job must still fail the sweep.

## Stage 1: Read Jenkins builds by number instead of listing them

### Description

In `shared/failed-runs.py`, replace the `allBuilds` paging in `_list_builds`:

- Read the newest build number from `job/<job>/job/<base_branch>/api/json` with tree `lastBuild[number]`. If `lastBuild` is null, the job has no builds.
- Walk down from that number, reading `job/<job>/job/<base_branch>/<n>/api/json` with tree `number,url,result,timestamp,building`. Stop after the first build older than the cutoff, at number 1, or after `MAX_BUILDS` numbers. Lower `MAX_BUILDS` from 500 to 100.
- Set `window_days: 1` in `shared/config.yaml`, in the `README.md` example, and as the default in `failed-runs.py`. Half-hourly Majordomo runs then need about 48 requests, so read builds one after another, without threads.
- Skip a number that returns HTTP 404 (a deleted build). `jenkins-get.sh` exits with the HTTP code modulo 256, so identify a 404 from `HTTP 404` in its stderr, not from the exit code.
- Retry any other failed request once. If it fails again, stop reading that job and report the existing `jenkins_unreachable` error. Stopping there keeps an unresponsive Jenkins from using up the job's 15-minute limit.

Remove `BUILD_LIST_FIELDS`, `BUILD_PAGE_SIZE` and the comment about large requests. Keep the output format and problem keys unchanged.

Update the fake `jenkins-get.sh` and build helpers in `test/bats/failed-runs.bats` to serve `lastBuild` and single builds. The same build URL is also used for the detail request (`BUILD_DETAIL_TREE`), so the fake must handle both trees. Replace the two paging tests. Check `docs/agent-workflow-spec.md` for any description of the listing.

### Acceptance Criteria
- No request uses `allBuilds`.
- With the shipped config, failures from the last 24 hours are found and older ones are ignored.
- Reading stops at the first build past the cutoff, and never exceeds `MAX_BUILDS` numbers.
- A missing build number (404) is skipped, and older builds are still read.
- A request that fails once and then succeeds causes no error. One that fails twice gives a `jenkins_unreachable` error for that job, and the other jobs are still processed.
- A job with no builds gives no problems and no error.
- `make test` passes.

## Stage 2: Keep an issue's run history after runs leave the window

### Description

`runs_comment` in `shared/failure_report.py` rebuilds an issue's run history from the runs in the current window. With a 24-hour window, the total would fall and older runs would vanish from the list each time a new failure arrives.

Store two more fields in the comment's hidden state: `total`, and `recent` (the last 10 runs: number, URL and start time). On each update, count only runs numbered above the job's `max_seen`, add them to `total`, and merge them into `recent`. If an existing comment has no `total`, start from the runs in the current window.

### Acceptance Criteria
- When a new run arrives after the earlier ones have left the window, the total goes up by one and the earlier runs stay listed.
- The list never exceeds 10 runs, newest first.
- Repeating a sweep over the same runs changes nothing.
- Comments with the old state format are still read.
- `make test` passes.

## Stage 3: Write structured errors in the sweep's run log

### Description

In `shared/file-failure-issues.py`, make every entry in the run log's `errors` a dict with `step`, `kind`, `message` and `next`, matching `_make_error` in `shared/majordomo.py`. Use these kinds:

| Step | Kind | When |
|---|---|---|
| `read_jenkins` | `config_load_failed` | `config.yaml` can't be loaded |
| `read_jenkins` | `failed_runs_failed` | `failed-runs.py` crashes or gives no usable output |
| `read_jenkins` | `jenkins_unreachable` | passed through from `failed-runs.py` |
| `check_majordomo` | `majordomo_stale` | the last run is too old, or none was found |
| `file_issues` | `list_issues_failed` | existing issues can't be listed |
| `file_issues` | `issue_write_failed` | creating or updating an issue fails |

Pass errors from `failed-runs.py` through with their own `step` and `kind`, adding `next`. Keep `errors` inside the `file_issues` step entry as strings. Exit codes do not change.

Add a test that gives a run log written by `file-failure-issues.py` to `failed-runs.py` as a build description, so the two formats can't drift apart again.

### Acceptance Criteria
- Every error path above produces a dict with non-empty `step`, `kind`, `message` and `next`.
- The round-trip test classifies a Jenkins timeout as `minordomo-sweep/read_jenkins/jenkins_unreachable`, with its message.
- Two sweep runs with that error file an issue whose body includes the message.
- `make test` passes.

## Stage 4: Record failures in the rest of the sweep job

### Description

A failure in `sweep-stale-tasks.sh`, `update-heartbeat.sh` or the job's setup is currently missing from the run log, so it would also be filed as `unknown/failed`.

- In `shared/run-sweep.sh`, remove any old log file at the start. Save each script's stderr to a temporary file and still print it to the console. After `file-failure-issues.py` has run, call `shared/write-job-error.sh` to append a one-line run log for each script that failed: step `stale_sweep` or `heartbeat`, kind `script_failed`. Append only after the filer, because it replaces the log file. If the filer itself fails without writing a log, append step `file_issues`, kind `script_failed`. `failed-runs.py` already reads several one-line logs from one description.
- In `minordomo-sweep/Jenkinsfile`, if the stage failed and `/tmp/sweep-run.log` is missing or empty, have the `post` block call `write-job-error.sh` with step `setup` and kind `job_failed` before it sets the description. Do not capture the setup output to a file: the shell trace includes the GitHub token, which Jenkins only masks in the console. The generic message is enough.
- Update the sweep section of `docs/agent-workflow-spec.md`: list the heartbeat as the third step, and say which failures the run log records.

### Acceptance Criteria
- If the heartbeat or stale sweep fails, the log holds both the filer's run log and a structured error for that script, and the job still exits non-zero.
- All three scripts still run when an earlier one fails.
- A successful sweep's log has no extra entries.
- A setup failure sets a build description that `failed-runs.py` classifies as `minordomo-sweep/setup/job_failed`.
- `make test` passes.

## After merging

Check that the next scheduled sweep succeeds and how long `read_jenkins` takes; neither can be tested outside Jenkins. Failures from before the merge stay in the 24-hour window under the old `unknown/failed` key, but those runs don't count towards refiling once #489 is closed as completed.
