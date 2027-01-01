# Pipeline failure: minordomo-steps unknown failed

Issue: https://github.com/wcjordan/minordomo/issues/474

## Overview

This issue isn't one failure. When a worker job fails, its Jenkinsfile calls `error()` before it saves the run log as the build description, so the cause is lost. The sweep then files every failure under `minordomo-steps/unknown/failed`.

The fix is to save the cause of every failed worker run. This does not fix whatever made those 13 runs fail, because that was only in the Jenkins console output. After this merges, each cause gets its own issue if it happens again. See `docs/research/minordomo-pipeline_failure_minordomo_steps_unknown_failed-474/findings.md`.

### Rules for every stage

- Put logic in `shared/` scripts with bats tests, and keep the Groovy small. The worker image can't run Groovy.
- Don't change `shared/publish-stage.sh`; #458 is changing it.
- Error entries use the existing format: `step`, `kind`, `message`, `next`, and `retried: false` if nothing will retry.
- Pass every new message through `safe_message` in `shared/failure_report.py`, which removes secrets and limits the length.
- Add new scripts to the tree in `docs/GETTING_AROUND.md`.

## Stage 1: Save the cause of every minordomo-steps failure

### Description

**Scripts**

- Add `shared/write-job-error.sh <report_file> <step> <kind> <message_file>`. It appends a one-line JSON run log with one structured error. The message is the last few non-empty lines of `<message_file>`, or a generic message if that is missing or empty.
- Extend `shared/write-worker-exit-error.sh` with an optional third argument, `claude`'s JSON output file. Add its `result` text to the message, so that a usage limit or API error is visible. For exit code 137, say the process was killed, often for running out of memory. Without the argument, or if the file is missing, empty or not JSON, keep today's message.
- Add `shared/collect-stage-reports.sh <output_file>`. It joins `/tmp/job-error.txt` and `/tmp/prompt-output-stage<N>.txt`, in numeric stage order, into the output file, and runs `notify-pr-discord.js` on each stage report. Missing files are fine, and a failed notification doesn't fail the script. Let an environment variable override the directory for tests.

**`minordomo-steps/Jenkinsfile`**

- **Setup:** run the bootstrap step with `returnStatus: true` and save its output to a file while still showing it in the console. Use `set +x` first, so that traced commands containing tokens aren't saved. If it fails, call `write-job-error.sh` with step `setup_workspace` and kind `setup_failed`, then fail the job.
- **No stages:** if the checklist has fewer than 1 stage, record step `read_checklist`, kind `no_stages`.
- **Claude:** pass `$STAGE_OUTPUT` to `write-worker-exit-error.sh`.
- **Saving:** move report collection and `currentBuild.description = ...` into a `finally` block around all work in the `worker` container, so that they run before any failure leaves the pod. If saving itself fails, log it without hiding the original error.
- **Pod lost or never started:** track the current step in a Groovy variable (`start_pod`, `setup_workspace`, `run_stage`). In the outer `catch`, if there is still no description, set one-line JSON with that step and kind `job_failed`. Build it only from fixed strings and the stage number. Don't use the exception's text.
- **Aborted or timed out:** catch `FlowInterruptedException` separately. Set the result to `ABORTED`, still save the finished stages' reports, and add no error, because `failed-runs.py` reports aborted runs itself. Keep sending the failure email for these runs.

Keep a fresh `withGitHubToken` for each step that needs GitHub, as now.

### Acceptance Criteria

- Bats tests cover `write-job-error.sh`: normal output, a missing file, quotes and newlines, and a token in the output being removed
- Bats tests cover `write-worker-exit-error.sh`: a `result` with an error, exit code 137, invalid JSON, and the existing two-argument call
- Bats tests cover `collect-stage-reports.sh`: stage 10 after stage 9, no reports, only a job error, and a failed notification
- A test passes the collected output of a failed publish, a failed setup and a non-zero `claude` exit through `failed-runs.py` as the build description, and gets a specific step and kind each time, never `unknown/failed`
- A test checks that `minordomo-steps/Jenkinsfile` sets the description in a `finally` block, so the order can't be broken again unnoticed
- `make test` passes

## Stage 2: Fix minordomo-step and the failure email

### Description

`shared/agent-pipeline.Jenkinsfile` loses the run log in the same way.

- Save the description in a `finally` block, before any failure leaves the pod. This includes the interactive `check-run-errors.py --transcript` check, which can also stop the job early.
- Record setup failures with `write-job-error.sh`, and a non-zero `claude` exit with `write-worker-exit-error.sh`, as in Stage 1. Interactive runs have no JSON output file, so leave that argument out.
- Use the same fallback for a lost pod, and the same handling of aborted runs.

In `vars/notifyFailure.groovy`, always include the build URL in the email. Today it is left out when there is a description, so without this change Stage 1 would remove the link from worker emails.

### Acceptance Criteria

- The description is set after a failed setup, worker, transcript check or publish, in both interactive and non-interactive runs
- The Jenkinsfile order test from Stage 1 also covers `shared/agent-pipeline.Jenkinsfile`
- The failure email has the build URL with and without a description
- `make test` passes

## Stage 3: Say why a stage name is unknown

### Description

Runs can still end without a run log, and `failed-runs.py` hides the reason when it can't look up the failed stage.

- **`shared/failed-runs.py`:** when `wfapi/describe` fails, keep using `unknown`, and add an entry to a new top-level `warnings` list with the job, the number of builds affected and the first error (e.g. `Jenkins GET returned HTTP 404`). One entry per job. Warnings don't change the exit code.
- **`shared/file-failure-issues.py`:** copy the warnings to the `read_jenkins` step of the run log. They don't fail the sweep.
- **`shared/failure_report.py`:** when a problem has kind `failed` and no message, add a line to the issue: these runs left no run log, so they may have different causes, and the cause is only in the console output.

**Docs**

- `CLAUDE.md`, next to the section on `sh` steps: a Jenkinsfile must save the run log to `currentBuild.description` before anything can fail the job, because the sweep and the failure email both read it.
- `docs/agent-workflow-spec.md`, in the sweep section: what `unknown` means, and that looking up stage names needs the Jenkins plugin "Pipeline: REST API" (`pipeline-rest-api`).

### Acceptance Criteria

- Tests cover a failed `wfapi` request giving one warning per job with the HTTP status, and no warning when it works
- A sweep with only warnings exits 0 and has them in its run log
- Tests cover the new issue line being present without a message and absent with one
- Existing issue keys don't change
- `make test` passes

## Not covered

- **The causes of the 13 runs.** Each will be filed separately if it happens again.
- **Work lost when `claude` exits non-zero.** Publishing is skipped, so the stage's unfinished work isn't saved and its claim is held for up to 12 hours. Tracked in #483.

## Check after merging

No test here runs a real Jenkinsfile, so check on Jenkins:

1. Run `minordomo-steps` with an `EPIC_KEY` for a repo that isn't in `shared/config.yaml`, such as `nosuchrepo-test-1`, and `START_STAGE_NUM` 1. It fails in setup, before it touches any repo.
2. The build description should contain `setup_failed`, and the email should have the error and the build URL.
3. Check that the next normal worker run still publishes its stages.
