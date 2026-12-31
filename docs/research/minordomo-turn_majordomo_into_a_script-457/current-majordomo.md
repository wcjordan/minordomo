# How Majordomo works today

Notes for #457, from reading `main` at 6d265e8. No tests were run for these notes: `bats` and `shellcheck` were not
available in the planning session.

## What each step needs

| Step | Calls | Needs judgement? |
|---|---|---|
| 1 Config | reads `shared/config.yaml` | no |
| 2 Schedule, usage | `check-schedule.py`, `check-usage.py`, run by the Jenkinsfile | no |
| pre-run | `requeue-planning.sh`, `advance-finished-epics.sh`, run by the Jenkinsfile; failures don't fail the build | no |
| 3 Ingest | `list-new-issues.sh`, `gh-state-label.sh` | no |
| 5 Planning | `gh-list-epics.sh`, `gh-list-impl-ready.sh`, `gh-state-label.sh`, `claude-trigger.sh` | no |
| 6 Checklist | clone, `plan-pr-state.sh`, `create-stage-checklist.py`, `gh-state-label.sh` | no |
| 8 Worker | `gh-list-impl-ready.sh`, `gh-claim-stage.sh`, `jenkins-trigger.sh` | no |
| 9 Finalize | `epic-pr-state.sh`, clone, `remove-planning-docs.sh`, `finalize-epic-pr.sh` | doc updates, PR title and body |
| 10 Close | `epic-pr-state.sh`, `gh api`, `gh-state-label.sh` | no |

Steps 4 and 7 are already placeholders.

## Things a script must handle that Claude handled silently

- **Git identity.** `remove-planning-docs.sh` commits, but nothing in Majordomo's setup sets a git author.
  `setup-workspace.sh` does it for workers with `GIT_AUTHOR_*` and `GIT_COMMITTER_*`.
- **Errors on stderr only.** `gh-list-impl-ready.sh` exits 0 when it skips a repo or epic it can't read, and prints a
  line starting `gh-list-impl-ready:`. Those lines have to reach the run log's `errors`.
- **Exit 1 means two things.** `check-schedule.py` and `check-usage.py` exit 1 for "skip", but a Python crash also exits
  1. Only JSON with `"action": "exit"` means skip.
- **`curl` in the two trigger scripts has no timeout**, so a caller must limit it.

## Problems in the current behaviour

- **Ingestion can strand an issue.** `pipeline-ingested` is added first. If adding `state:planning` then fails, the issue
  counts as ingested but has no state, so nothing picks it up again. Reversing the order could cause a second planning
  launch. GitHub's endpoint accepts several labels in one request, which avoids both.
- **A failed worker launch keeps its claim.** Step 8 doesn't release it, so the epic waits for the 12-hour sweep.
- **Over the usage limit, Claude is still started**, only to log that it should not run.

## Which scripts write

A dry run reaches these writes through scripts it has to call to read state:

- `list-new-issues.sh` → `ensure-gh-labels.sh` creates missing labels
- `gh-list-impl-ready.sh` → `gh-checklist.sh first-unchecked` → `gh-verify-trusted-edit.sh` adds a label and comments
- `requeue-planning.sh` and `advance-finished-epics.sh` change labels through `gh-state-label.sh`; the first also comments

## Who reads the run log

- `notify-pr-discord.js` reads `steps[].ready_pr_urls`
- `check-run-errors.py` looks for `status: failure` or a non-empty `errors`
- The failure email's body is the build description, which the Jenkinsfile sets from the output files

The first two accept a run log on a single line, not only in a fenced block. Neither uses step names. Nothing reads
`work_check`.

## GitHub calls

`epic-pr-state.sh`, `list-new-issues.sh` and `finalize-epic-pr.sh` use `gh pr` and `gh issue`. `CLAUDE.md` leaves existing
uses to a separate epic. Marking a draft PR ready has no REST endpoint, so `gh pr ready` has to stay in any case.

`test/fixtures/fake-gh.py` only supports `gh api`, so testing whole steps means teaching it those `gh pr` and `gh issue`
calls.

## Switching over

- The live Majordomo runs from `main`. Stages collect on the feature branch, so nothing changes for it until the epic's
  PR is merged. The old agent therefore finalizes this epic, and the new script's first real job is to close it.
- `jenkins-trigger.sh` uses `/job/<name>/job/<branch>/`, so the Jenkins jobs are multibranch. Whether they also build
  feature branches could not be checked from here. The cron trigger only applies on `main`, but a build started by a push
  would run Majordomo for real.
- GitHub App tokens are only guaranteed for about 45 minutes, and Majordomo binds one for its whole run.

## Related

#458 (worker in cloud sessions) is on hold for this epic. It changes the worker launch, so that should stay one function.
