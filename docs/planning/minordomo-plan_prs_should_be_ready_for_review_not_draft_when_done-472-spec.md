# Plan PRs should be ready for review, not draft

Issue: https://github.com/wcjordan/minordomo/issues/472

## Problem

The planning agent opens the plan PR once the spec is finished, so the PR should be ready for review straight away.
`minordomo-plan/system-prompt-cloud.md` doesn't say so, and Claude Code cloud sessions are told by default to open PRs
as drafts. Whether a plan PR ends up as a draft therefore depends on which instruction the agent follows.

## Approach

State the wanted behavior in the planner prompt, pass `draft=false` explicitly, and have the agent check the result.
Add a test so the setting isn't dropped in a later edit.

The feature → base PR still opens as a draft. The Librarian's PRs are out of scope.

## Stage 1: Open plan PRs ready for review

### Description

1. In `minordomo-plan/system-prompt-cloud.md`, "Spec Path" step 4 (**Create the plan PR**):
   - Say that the plan is complete at this point, so the PR must be ready for review, and that this overrides any
     default session instruction to open PRs as drafts.
   - Add `-F draft=false` to the `gh api` command. It must be `-F`, because `-f` would send the string `"false"`.
   - Say to check `draft` in the response. If it is `true`, mark the PR ready with
     `gh api repos/wcjordan/$REPO/pulls/<number>/ccr/ready_for_review --method POST`, a route that only exists in cloud
     sessions. If that fails, note it in the `open_pr` step's `message` and continue: the plan PR exists, so the run
     has still succeeded.
   - Keep the command inline. The planner runs in the target repo, where this repo's `shared/` scripts don't exist.
2. In `test/validate-prompts.py`, require the phrase `-F draft=false` in the planner prompt. Extend the existing
   required-phrase check for the worker prompt to cover both prompts (e.g. a dict of prompt path to phrases) rather
   than adding a second copy of it. Keep the worker's phrases, and update the module docstring.
3. In `docs/WORKFLOWS.md`, update the **task → feature PR** bullet to say that the plan PR is opened ready for review.

### Acceptance Criteria

- The plan PR command in `minordomo-plan/system-prompt-cloud.md` passes `-F draft=false`.
- The step says that the PR must not be a draft, that this overrides session defaults, and what to do if the response
  shows a draft.
- `python3 test/validate-prompts.py` passes, and fails if `-F draft=false` is removed from the planner prompt or any of
  the existing phrases is removed from the worker prompt.
- `docs/WORKFLOWS.md` says plan PRs are opened ready for review.
- `shared/ensure-epic-pr.sh` is unchanged.
- `make test` passes.
