# Research: running the worker in Claude Code cloud sessions

## What exists now

- `shared/majordomo.py` `step_launch_worker` claims the epic (`stage-in-progress`), then calls `jenkins-trigger.sh minordomo-steps`. A failed trigger releases the claim; a timed-out one keeps it. This is the only place workers are started.
- `shared/publish-stage.sh` runs in the worker's checkout. Sections 1-3 (verify the report, fold, push) depend on that checkout. What follows (open the draft PR, tick, move to final review, release the claim) needs only GitHub.
- `setup-workspace.sh` merges the base branch into the feature branch before stage 1, and pushes it.
- `sweep-stale-tasks.sh` releases claims after 12 hours, whoever holds them.
- `requeue-planning.sh` is the precedent for noticing a finished planning session: it compares label times from the issue timeline.
- `run-finalizer.py` is the precedent for Majordomo cloning a repo and pushing as the bot. It removes credentials starting `CLAUDE_ROUTINE_` from Claude's environment, so new credentials should keep that prefix.
- `claude-trigger.sh` is planner-only: fixed payload, `CLAUDE_ROUTINE_FIRE_URL_<REPO>` and `CLAUDE_ROUTINE_TOKEN_<REPO>`.
- Jenkins fails a build whose `credentials()` binding doesn't exist. Binding the worker routine's credentials before they are created would stop every Majordomo run.
- Majordomo never runs twice at once (`disableConcurrentBuilds`), so publishing from it can't race with launching.

## Who GitHub sees

Checked from this planning session and the repo's activity log:

- Cloud sessions push and comment as `wcjordan`. Jenkins pushes and comments as `jenkins-flipperkid[bot]`.
- So a rule on `feature/*` must not let `wcjordan` or admins bypass it, or sessions can too. The [routines docs](https://code.claude.com/docs/en/routines) say the same: rules apply to the GitHub access you connected.
- A session can't post as the bot, so a comment by the bot is a record that a session can't forge. Anyone can comment on a public repo, so the author must be checked.
- The planner creates `feature/<epic-key>` from a session, as `wcjordan`. A rule restricting branch creation would break that.

Repo settings: squash merges only; head branches are deleted on merge; the only ruleset covers the default branch. Nothing protects `feature/*`: this session created one.

## Cloud sessions

- `CLAUDE_CODE_REMOTE_SESSION_ID` is set (`cse_...`), and `https://claude.ai/code/<id>` is the session's link.
- Firing a routine is limited to 30 per hour per routine. Runs are rejected when the subscription limit is reached.
- The docs describe no way to ask for a session's state from outside, nor to stop one.
- The session's default instructions tell it to open a draft PR after pushing. The worker prompt has to override that.
- `make test` takes over 2 minutes, so it needs a longer Bash timeout (`docs/setup/cloud-session-tests.md`).

## Not verified

`docs.github.com` is blocked from this environment, and this session can't edit rulesets. Two behaviours are unconfirmed:

- whether "require a pull request" also blocks creating a matching branch
- whether "restrict deletions" stops GitHub deleting head branches after a merge

The plan avoids depending on either: the bot creates and deletes feature branches. The setup guide includes a check of the finished rule.
