# Findings: minordomo-steps unknown failed (#474)

## What the issue title means

`shared/failed-runs.py` uses `<job>/unknown/failed` only when a `FAILURE` build has no structured error in its
description **and** the failed stage's name can't be found. Both happened in all 13 runs. So the issue is not one failure:
it collects every `minordomo-steps` failure, whatever its cause.

## Why there is no structured error

In `minordomo-steps/Jenkinsfile`, `error("worker job failed ...")` runs before `currentBuild.description = output`. A
worker or publishing failure writes its structured error to `/tmp/prompt-output.txt`, then the exception skips the
line that saves it. The pod is deleted and the error is lost. The description is only set when the job succeeds, or when
all stages exit 0 but a run log contains errors.

Other failures never write one:

- setup (`bootstrap.sh`, reading the checklist) fails the `sh` step directly
- fewer than 1 stage calls `error()`
- the pod doesn't start, or dies partway

`shared/agent-pipeline.Jenkinsfile` (`minordomo-step`) has the same ordering bug. In interactive runs,
`check-run-errors.py --transcript` can also stop the job before the description is set. The sweep doesn't read this job,
but its failure email uses the description.

The plan for #461 assumed the description was present after a failure, so this wasn't noticed.

## Why the stage name is unknown

`_get_wfapi_stage` returns `unknown` if the `wfapi/describe` request fails, and hides the error. With a working response
it would return `worker`, as the job has one stage. So the request very probably fails every time. The likely cause is
that the "Pipeline: REST API" plugin isn't installed (HTTP 404), but this can't be checked without Jenkins access.

Reproduced with a fake `jenkins-get.sh`: an empty description and a 404 from `wfapi` give exactly
`minordomo-steps/unknown/failed`. With a `wfapi` response the key is `minordomo-steps/worker/failed`.

## What the runs really failed on

Not known: it was only in the Jenkins console output, which the planner can't read. From GitHub timelines:

| Run | Epic | Last stage published | What happened next |
|---|---|---|---|
| #45 (probably) | #446 | 6 of 7, 01:21Z, 56 min after the start | The claim was held until the sweep released it at 12:43Z. Fits the one-hour token expiry fixed in #454. |
| #51 | #457 | 3 of 6, 02:36Z | The claim was removed by hand. After #454. |
| #55 | #461 | 4 of 7, 20:50Z | The claim was removed by hand. After #454. |

In all three, no `needs-input` label was added and the claim was kept. So the worker didn't use its own error exit: either
`claude` exited non-zero (or was killed), or publishing failed. All three epics were finished by a later run.

## Other facts the plan relies on

- `write-worker-exit-error.sh` records `claude exited N without a run log`, but not the reason, which is in the
  `result` field of `claude`'s JSON output (e.g. a usage limit).
- `failed-runs.py` already handles `ABORTED` builds separately, so those don't need a structured error.
- `notifyFailure.groovy` leaves the build URL out of the email when there is a description. Worker emails have had the
  URL only because their description was missing.
- `/bin/sh` is bash in the image. Jenkins runs `sh` steps with `-x`, so captured stderr would include traced commands
  with unmasked tokens unless `set +x` is used.
- The worker image has no Java or Groovy, so a worker can't run a Jenkinsfile. Logic in shared scripts can be tested.
- #458 is being implemented and changes `publish-stage.sh`. All repos stay on Jenkins when it merges, so this fix is
  still needed.
