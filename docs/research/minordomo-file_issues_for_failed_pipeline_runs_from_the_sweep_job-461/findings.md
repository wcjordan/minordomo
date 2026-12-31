# Research: filing issues for failed pipeline runs

Checked against `main` at 8a0dbb3, after #457 landed as PR #462.

## What a run leaves in Jenkins

| Job | Build description (`currentBuild.description`) | On abort or timeout |
|---|---|---|
| `majordomo` | All stdout of `shared/majordomo.py`, ending with the run log as one JSON line | The JSON is only printed at the end, so it is missing. `/tmp/run.log` has it up to the last finished step but is not kept. `[run did not finish]` is appended. |
| `minordomo-steps` | Per stage: the agent's text (run log in a fenced JSON block), token usage, then the one-line JSON of `publish-stage.sh` | Description missing. The `catch` sets the result to `FAILURE`, even for a timeout. |
| `minordomo-sweep` | None | None. `sweep-stale-tasks.sh` always exits 0, so today only infrastructure problems fail it. |

- The Jenkins JSON API returns the description, so a run log can be read without touching the console output.
- Majordomo errors are objects: `step`, `kind`, `message`, `next`, optional `repo` and `issue`. `message` can hold up to
  500 characters of a script's stderr.
- Worker errors are plain strings: free text written by Claude, and one string from `publish-stage.sh`. They have no `kind`.
- If `claude` exits non-zero, `publish-stage.sh` never runs, and no run log says so.
- In `minordomo-steps` the `Worker` stage is inside `node()`. If the pod never starts, the build has no stages at all.
- The name of the failed stage comes from `<build>/wfapi/describe` (Pipeline: REST API plugin, part of Stage View).
  Could not check from a cloud session that it is installed, so the code needs a fallback.
- Jobs are multibranch: `https://jenkins.${ROOT_DOMAIN}/job/<job>/job/<branch>/`. Auth is
  `JENKINS_USERNAME:JENKINS_API_KEY`, as in `shared/jenkins-trigger.sh`. The `jenkins-api-key` credential exists already;
  only the sweep's Jenkinsfile doesn't bind it.
- The sweep's cron has no branch guard, unlike Majordomo's.

## Who files the issue: the author check

The same GitHub App account is spelled in three ways:

| Source | Login |
|---|---|
| `gh issue list --json author` | `app/jenkins-flipperkid` |
| REST `user.login` | `jenkins-flipperkid[bot]` |
| GraphQL `editor.login` | `jenkins-flipperkid` |

- `gh-list-epics.sh` and `gh-verify-trusted-edit.sh` strip `[bot]`, so they accept the App.
- **`list-new-issues.sh` compares the `gh issue list` login as it is, so it rejects issues filed by the App.** (The `app/`
  prefix is how `gh` prints bot authors. GraphQL is blocked in cloud sessions, so this was not reproduced live.)
- The planning agent's prompt lists `jenkins-flipperkid` and compares it to the REST `user.login`, so it could also ignore
  a filed issue's body as untrusted.

## Labels

- `backlog` exists in minordomo. `list-new-issues.sh` and `gh-list-epics.sh` both exclude it.
- `POST /issues` accepts labels, so there is no moment without `backlog`. GitHub silently drops labels if the token may
  not set them, so the response has to be checked.
- When an epic's PR merges, Majordomo closes its issue but `pipeline-ingested`, the feature branch and the merged PR all
  remain. Reopening such an issue would not plan it again: it is no longer new, and its key points to the old PR.

## Other facts

- `test/fixtures/fake-gh.py` has no issue creation, comment listing, comment editing, or `closed_at`/`state_reason`.
- CI installs only `pyyaml`, so scripts under test can't import `requests`. Existing Jenkins calls use `curl`.
- The App has already changed `.github/workflows/ci.yml` (#444), so a worker can push workflow files.
- The Jenkins host name is not written in this repo. Links to runs will make it public.
- Epic keys contain the issue title, which may come from a private repo. `<repo>#<number>` does not.
