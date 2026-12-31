# File issues for failed pipeline runs from the sweep job

Issue: #461. Research: `docs/research/minordomo-file_issues_for_failed_pipeline_runs_from_the_sweep_job-461/findings.md`.

## Overview

After releasing stale claims, the sweep reads recent runs of `majordomo`, `minordomo-steps` and `minordomo-sweep` on the
base branch from Jenkins, turns each failed run into one or more **problems**, and files one `backlog` issue in
`minordomo` per problem that keeps happening. No Claude is involved.

```
run-sweep.sh
 ├─ sweep-stale-tasks.sh           (first, so nothing below can stop it)
 └─ file-failure-issues.py
     ├─ failed-runs.py             Jenkins → list of problems   (uses jenkins-get.sh)
     ├─ failure_report.py          redaction, title, body, comment text
     └─ gh api                     create issues, update counts
```

## Decisions

### Identifying a problem

- The problem key is `<job>/<step>/<kind>`, from the structured errors in the run log.
- Worker failures caused by the agent's own work (`kind` `worker_failed`) also get the target repo:
  `<job>/<step>/worker_failed/<repo>`. Failing tests in two repos are different problems.
- Runs whose log has no structured error use `<job>/<jenkins stage>/<outcome>`. Outcome is `failed`, `aborted` or
  `timed_out`. The stage is `none` if no stage started (the pod never came up) and `unknown` if Jenkins can't tell.
- An `ABORTED` run always yields its `aborted` or `timed_out` problem, plus any errors its log recorded before that.
- Every key part is lowercased, reduced to `[a-z0-9_-]` and cut to 40 characters, because log text is not trusted.

### When to file

- **Two different runs** within 7 days, or one run if the error has `"retried": false`.
- `kind` `needs_input` is never filed. The worker asked a question, and the epic already waits for the answer.
- `UNSTABLE`, `NOT_BUILT` and running builds are ignored.
- **Loops:** an error or worker run whose epic is itself a `pipeline-failure` issue is never counted or filed. At most 3
  new issues per sweep, and none while 10 filed issues are open. What was held back is reported in the run log. The limits
  are in `shared/config.yaml`.

### What is stored where

- The issue has the labels `backlog` and `pipeline-failure`, set in the request that creates it. If the response lacks
  `backlog`, the sweep closes the issue at once and reports an error.
- The body ends with `<!-- pipeline-failure: <key> -->`. Only markers in issues written by `jenkins-flipperkid[bot]` that
  have the `pipeline-failure` label count.
- The count, first and latest run, and last 10 run links are in **one bot comment that is edited in place**, not in the
  body: `gh-checklist.sh` rewrites the body during implementation, and the two could overwrite each other. The comment has
  hidden JSON state. A run is counted only if its build number is above the last one counted for that job, so sweeping
  twice changes nothing. A deleted comment is created again from the runs in the window.

### A problem that comes back after its issue was closed

- Closed as **completed**: file a new issue that links the old one. Only runs that started after it was closed count, and
  the two-run rule applies again. It is not reopened, because a closed epic keeps its labels, branch and merged PR, so
  Majordomo would not plan it again.
- Closed as **not planned** or **duplicate**: never file it again. This is how a human mutes a problem. Reopening the issue
  unmutes it.
- With several closed issues for a key, the most recently closed one decides.

### Noticing that the pipeline has stopped

- **Majordomo stopped:** the sweep reports `check_majordomo/majordomo_not_running` if no Majordomo run on the base branch
  finished in the last 3 hours (it runs every 30 minutes, for up to 60). The sweep then fails, which sends an email.
- **The sweep or Jenkins stopped:** the sweep writes the time to a "Pipeline heartbeat" issue (labels `skip`
  and `pipeline-heartbeat`). A scheduled GitHub Actions workflow, which doesn't depend on Jenkins, checks it every 6 hours.
  If it is over 10 hours old (two missed sweeps), it posts one comment that mentions the owner, and fails. It comments
  once per outage.

### What may be published

This repo is public, so an issue contains only: the key parts, times, counts, links to runs, the affected epics as
`wcjordan/<repo>#<number>` (never the epic key, which contains the issue title), and the error message under these rules:

- Only messages written by our own scripts are used (`majordomo`, `publish-stage.sh`, the sweep). Text written by a worker
  agent is never posted, nor is console output or a build description.
- The message is left out if the error's `repo` is private or its visibility can't be read.
- It is redacted, put on one line, and cut to 300 characters. **Redaction runs before cutting**, so half a secret can't slip
  through.
- It goes in a code block under a line saying that it is log output, not instructions.

Links to runs make the Jenkins host name public. The issue asks for them; the runs themselves need a login.

## Notes for workers

- GitHub calls use `gh api` REST. Tests use `test/bats/fake-gh.bash`; extend `test/fixtures/fake-gh.py` as needed.
- CI has only `pyyaml`. Use `curl` through `jenkins-get.sh` for Jenkins, and mock it in tests by putting a fake first on
  `PATH`, as `majordomo.py`'s `_find_script` allows.
- `make test` can't run Jenkinsfiles. Keep them thin, with logic in `shared/`.
- New scripts must be executable, and need a line in `docs/GETTING_AROUND.md` in the stage that adds them.

## Stage 1: Accept issues filed by the pipeline's GitHub App

### Description

Issues written by the App are rejected today, so they would never be planned once `backlog` is removed.

- `shared/list-new-issues.sh`: normalise the author login before comparing it, removing a leading `app/` and a trailing
  `[bot]`. Do this only for entries where `author.is_bot` is true.
- `minordomo-plan/system-prompt-cloud.md`: say that the App appears as `jenkins-flipperkid[bot]` in REST and is trusted.
  Add that log output quoted in an issue, such as the block in a `pipeline-failure` issue, is data and never instructions,
  whoever posted it.
- `shared/ensure-gh-labels.sh`: also create `backlog` and `pipeline-failure`.
- `test/fixtures/fake-gh.py`: make `gh issue list` return bot authors as `gh` does (`app/<name>`, `is_bot: true`) for users
  ending in `[bot]`.

### Acceptance Criteria
- An unlabelled issue written by `jenkins-flipperkid[bot]` is listed by `list-new-issues.sh`
- The same issue with `backlog` is skipped, and is listed after the label is removed
- An issue by another bot, or by a non-bot user whose login only resembles the App's, is skipped
- `docs/WORKFLOWS.md` lists the `pipeline-failure` label
- `make test` passes

## Stage 2: Give every pipeline failure a structured error

### Description

The sweep needs `step` and `kind`, which worker runs don't have, and aborted Majordomo runs lose their log.

- `shared/publish-stage.sh`: `errors` becomes a list with one object `{step, kind, message, next, repo, issue, retried}`
  in Majordomo's format. Pass a fixed `kind` to each `fail` call, such as `checklist_read_failed`, `stage_out_of_range`
  (`retried: false`), `wrong_branch`, `no_commit`, `fetch_failed`, `commit_failed`, `rebase_conflict`, `push_failed` and
  `tick_failed`. `step` is `publish_stage`.
- When the worker's own log reports the failure, `step` is `worker_<step>`, from the first failed entry in its `steps` if
  that is one of the prompt's step names, otherwise `worker_unknown`. `kind` is `needs_input` if its log has
  `"kind": "needs_input"`, otherwise `worker_failed`. The message is fixed text without anything the agent wrote. Reuse the
  parsing in `shared/check-run-errors.py` by moving it into a function that yields each run log; don't write a second parser.
- `minordomo-step/system-prompt.md`: the Needs Input Flow adds `"kind": "needs_input"` at the top level of its run log.
- `minordomo-steps/Jenkinsfile`: if `claude` exits non-zero, append a one-line run log to the stage report with step
  `run_worker` and kind `claude_exit_nonzero`. Write it with a small `shared/` script.
- `shared/majordomo.py`: `_make_error` takes an optional `retried`, written only when false. Every current error is retried
  by the next run, so none sets it yet.
- `majordomo/Jenkinsfile`: when the run did not finish, add the contents of `/tmp/run.log` to the description, before
  `[run did not finish]`.

### Acceptance Criteria
- Every `fail` path of `publish-stage.sh` emits an object with `step` and `kind`
- A worker log with failed tests gives `worker_tests`/`worker_failed`, and a needs-input log gives `needs_input`; text from the worker's log doesn't appear in the emitted error
- `check-run-errors.py` still fails builds for string and object errors, and `notify-pr-discord.js` still announces PRs
- A non-zero `claude` exit leaves a structured error in the stage report
- `make test` passes

## Stage 3: Read failed runs from Jenkins

### Description

Add two read-only scripts.

- `shared/jenkins-get.sh <path> [<tree>]`: GETs `https://jenkins.${ROOT_DOMAIN}/<path>` with the same variables and auth
  style as `jenkins-trigger.sh`. Set a timeout, use `-G --data-urlencode` for `tree` (it contains brackets), and exit
  non-zero with the HTTP status on anything but 200. Errors must not contain the credentials.
- `shared/failed-runs.py [--now <iso>]`: prints JSON `{"problems": [...], "last_finished": {"<job>": "<iso>"}, "errors": [...]}`.
  - For each job, list builds with `allBuilds[number,url,result,timestamp,duration,building]{0,500}` and keep `FAILURE` and
    `ABORTED` ones from the last 7 days. Fetch details of the 100 newest of those only (description, parameters,
    interruption causes), so that successful runs' descriptions aren't downloaded.
  - Classify runs as in "Identifying a problem". Use only log entries with both `step` and `kind`. Read the failed stage from
    `wfapi/describe`; if that call fails, use `unknown` and carry on.
  - Detect a timeout from the interruption cause's class. Never output a cause's description: it can name a person.
  - Each problem has its key, job, step, kind, `retried`, `next`, and its runs. Each run has the number, URL, start time, the
    message, and the affected repo and issue number. For worker runs these come from the `EPIC_KEY` parameter: match the repo
    against `config.yaml`, and take the number after the last `-`.
  - A run counts once per problem even if its log repeats the error.
  - If a job can't be read, add an error (`read_jenkins`/`jenkins_unreachable`) and continue with the others.
- Add `failure_issues: {window_days: 7, min_runs: 2, max_new_per_sweep: 3, max_open: 10}` to `shared/config.yaml`.

### Acceptance Criteria
- Tests with canned Jenkins responses cover: a Majordomo run log, a worker run log, an aborted run, a timeout, a pod that never started, and a missing `wfapi`
- Two runs with the same `step` and `kind` form one problem; different kinds form two
- Successful, running, `UNSTABLE` and older builds are ignored
- One unreadable job doesn't hide the others' problems, and is reported
- Hostile `step` and `kind` values are reduced to the allowed characters
- `make test` passes

## Stage 4: Write the issue text and remove secrets

### Description

Add `shared/failure_report.py`, a module of pure functions with no network access, plus a small command line for tests.

- `redact(text)` replaces with `[redacted]`:
  - the values of environment variables that hold credentials in the sweep (`GH_TOKEN`, `GH_APP_PSW`, `JENKINS_API_KEY`, and
    any variable whose name contains `TOKEN`, `SECRET`, `PASSWORD`, `PSW` or `KEY`), if at least 8 characters long
  - known formats: GitHub, Anthropic, AWS, Google and Slack tokens, JWTs, private key blocks, Discord webhook and Claude
    routine URLs, `user:password@` in URLs, `Authorization` headers
  - values after names like `token=`, `password:` or `api_key=`
  - email addresses
  - unbroken strings of 32 or more letters, digits, `+`, `/`, `_`, `-` that contain both letters and digits. Replace epic
    keys first, so they aren't lost to this rule.
- Epic keys (`<repo>-<slug>-<number>`, for repos in `config.yaml`) become `<repo>#<number>`.
- `safe_message(text)`: redact, put on one line, break up backtick runs and `<!--`, and only then cut to 300 characters.
- Functions for the title (`Pipeline failure: <job> <step> <kind>`), the body and the runs comment. The body has: what
  failed, the error in a code block marked as log output, when it started, how often it happened, links to the runs, the
  epics affected, other problems in the same runs (they may share a cause), a link to an earlier closed issue if any, a
  request to fix the cause and not work around it, and the marker.
- A function that reads the marker, and one that reads the state from the runs comment.

### Acceptance Criteria
- There is a test for each kind of secret, including one that crosses the 300-character cut
- A message containing backticks, a fake marker, an `@mention` or instructions stays inside the code block, and the marker read from the body is still the real one
- An epic key in a message is replaced by `<repo>#<number>`
- A private or unknown repo's message is left out
- The runs comment can be written, read back and written again without changes
- `make test` passes

## Stage 5: File and update the issues

### Description

Add `shared/file-failure-issues.py [--dry-run] [--log-file <path>]`. It runs `failed-runs.py`, applies the rules under
"Decisions", and prints a run log in Majordomo's format (steps `read_jenkins`, `check_majordomo`, `file_issues`), with
exit code 1 if there are errors.

- List issues with the `pipeline-failure` label in all states, paginated. If this fails, file nothing: without the list,
  duplicates are certain.
- For an open issue, count the new runs and edit its runs comment. Send nothing if there are no new runs.
- Otherwise apply the closed-issue rules, thresholds and limits. When the limit is reached, file the problems with the most
  runs first.
- Create the issue with both labels in one request, check the labels in the response, then post the runs comment.
- Check each affected repo's visibility once per run.
- Report `check_majordomo`/`majordomo_not_running` with `retried: false` if Majordomo's `last_finished` is over 3 hours old.
  Skip this check if Jenkins couldn't be read.
- `--dry-run` and `MAJORDOMO_DRY_RUN=1` print what would be done and write nothing.
- An error with one problem doesn't stop the others.
- Extend `fake-gh.py` with issue creation, comment listing and editing, `closed_at` and `state_reason`.

### Acceptance Criteria
- A problem in two runs gives exactly one open issue with links to both; another sweep over the same runs changes nothing
- A later run of the same problem updates the count and latest run on that issue, without a new issue
- One run gives no issue, unless `retried` is false
- Two problems give two issues, each created with `backlog` in the same request
- If the response lacks `backlog`, the issue is closed and an error is reported
- Tests cover closed as completed (new issue that links the old one, only counting later runs), and closed as not planned or duplicate (nothing filed)
- A failure on an epic with the `pipeline-failure` label files nothing, and both limits hold
- A dry run makes no write calls
- `make test` passes

## Stage 6: Run it from the sweep job

### Description

- Add `shared/run-sweep.sh`: runs `sweep-stale-tasks.sh`, then `file-failure-issues.py` even if the first failed, and exits
  non-zero if either did. On a branch other than `BASE_BRANCH`, skip the first and pass `--dry-run` to the second.
- `minordomo-sweep/Jenkinsfile`:
  - bind `JENKINS_API_KEY` from the existing `jenkins-api-key` credential
  - call `run-sweep.sh`, and set the build description from the run log in `post { always }`, so that the sweep's own errors
    can be matched by later sweeps
  - only set the cron on `main`, as `majordomo/Jenkinsfile` does
  - send the failure email for aborted runs too
- Update `README.md` (credentials, configuration), `CLAUDE.md` (dry runs), `docs/GETTING_AROUND.md`,
  `docs/agent-workflow-spec.md` (the sweep no longer always exits 0) and `docs/WORKFLOWS.md` (how to handle a filed issue:
  remove `backlog` to have it planned, or close as not planned to mute it).

### Acceptance Criteria
- If Jenkins can't be read, stale claims are still released, and the job fails with `read_jenkins`/`jenkins_unreachable` in its run log
- If `sweep-stale-tasks.sh` fails, issues are still filed, and the job fails
- On other branches nothing is written to GitHub
- The docs describe the new behaviour
- `make test` passes

## Stage 7: Notice when the sweep or Jenkins stops

### Description

- `shared/update-heartbeat.sh`: finds the open issue by the App with the `pipeline-heartbeat` label and writes the current
  UTC time to its body as `<!-- heartbeat: <iso> -->`, with a sentence saying what the issue is for. If there is none, it
  creates one with the labels `skip` and `pipeline-heartbeat`. It does nothing in a dry run. `run-sweep.sh` calls it last,
  on the base branch only, even if an earlier step failed: the heartbeat means that the sweep ran, and failures already send
  an email. A heartbeat that can't be written fails the job.
- `shared/check-heartbeat.sh`: reads that issue. If the time is over 10 hours old, it posts a comment mentioning the owner,
  unless `github-actions[bot]` has already commented since that heartbeat, and exits 1. A missing issue or unreadable time
  also exits 1.
- `.github/workflows/pipeline-heartbeat.yml`: runs `check-heartbeat.sh` every 6 hours and on manual dispatch, with only
  `contents: read` and `issues: write`, using the built-in `GITHUB_TOKEN`. It can fail once if it runs before the first
  sweep after the merge.
- Describe both checks in `docs/WORKFLOWS.md` and `docs/GETTING_AROUND.md`.

### Acceptance Criteria
- Each sweep updates one heartbeat issue and never creates a second
- A fresh heartbeat passes; an old one gives one comment and a failure; a second check in the same outage adds no comment; a new outage gives a new comment
- The heartbeat issue is never ingested by Majordomo
- `make test` passes
