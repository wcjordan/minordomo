# Plan PR draft state

Issue #472 has a title and no body: "plan PRs should be ready for review (not draft) when done".

## Who opens the plan PR

The planning agent, in a Claude Code cloud session, following "Spec Path" step 4 of
`minordomo-plan/system-prompt-cloud.md`. No script or Jenkins job is involved. The agent opens the PR only after the
spec is committed and pushed, so a plan PR is done as soon as it exists.

## Why it can be a draft

- The step's `gh api .../pulls` command doesn't pass `draft`, and the prompt doesn't say which state is wanted.
- The cloud session's own instructions tell Claude to create pull requests as drafts. With nothing in our prompt to
  override that, an agent may add `draft=true`.
- It is not consistent. Plan PRs #451, #460, #465, #467, #470 and #473 in this repo have no `ready_for_review` event, so
  there is no evidence here of a draft one. Other target repos were not checked (this session can't read them).
- Librarian PRs #447 and #449 were opened as drafts and marked ready by hand. `minordomo-librarian/system-prompt.md`
  has the same gap. That is outside this issue.

## API facts

- `POST /repos/{owner}/{repo}/pulls` takes a boolean `draft`. Use `-F draft=false`; `-f` sends a string.
- REST can't change `draft` on an existing PR. GitHub only offers that through GraphQL, which cloud sessions block.
- Cloud sessions provide a replacement route, `POST repos/{owner}/{repo}/pulls/{n}/ccr/ready_for_review`. An error
  response from the session's GitHub proxy lists it; it was not called during planning. It doesn't exist outside them.

## Effects elsewhere

- `shared/plan-pr-state.sh` only reads merged/open state, so Majordomo behaves the same for draft and ready plan PRs.
- Plan PRs send no Discord message, whatever their state.
- The feature → base PR is meant to start as a draft (`shared/ensure-epic-pr.sh`) and must not change.

## Where the change can go

The planner runs in the target repo, which has no `shared/` directory, so the command must stay inline in the prompt.
`test/validate-prompts.py` already checks the worker prompt for required phrases and can do the same for this one.
Routines fetch the prompt from `main`, so the fix applies to every repo from the first session after the merge.
