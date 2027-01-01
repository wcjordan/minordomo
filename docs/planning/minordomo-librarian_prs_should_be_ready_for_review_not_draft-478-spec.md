# Librarian PRs should be ready for review, not draft

Issue: https://github.com/wcjordan/minordomo/issues/478

## Problem

The Librarian's PRs #447 and #449 were opened as drafts and had to be marked ready by hand.
`minordomo-librarian/system-prompt.md` doesn't say which state it wants, and Claude Code cloud sessions are told by
default to open PRs as drafts.

## Approach

Apply the fix planned for plan PRs in #472: state the wanted behavior in the prompt, pass `draft=false` explicitly, have
the agent check the result, and add a test so the setting isn't dropped in a later edit.

The feature → base PR still opens as a draft. Plan PRs are handled by #472.

## Stage 1: Open Librarian PRs ready for review

### Description

1. In `minordomo-librarian/system-prompt.md`, Step 4, item 5 (**Open a PR to `main`**):
   - Say that the work is complete at this point, so the PR must be ready for review, and that this overrides any
     default session instruction to open PRs as drafts.
   - Add `--field draft=false` to the `gh api` command. Don't use `-f` or `--raw-field`, which would send the string
     `"false"`.
   - The command's `--jq '.html_url'` hides the draft state. Change it so the PR's number, `draft` value and URL are all
     printed.
   - Say that if `draft` is `true`, the agent must mark the PR ready with
     `gh api repos/wcjordan/minordomo/pulls/<number>/ccr/ready_for_review --method POST`, a route that only exists in
     cloud sessions. If that fails, it should say so in the run summary and continue: the PR exists, so the run has
     still succeeded.
2. In `test/validate-prompts.py`, require the phrase `--field draft=false` in the Librarian prompt.
   - #472 changes the required-phrase check to a mapping of prompt path to phrases. If that is already on this branch,
     add an entry to it.
   - If not, make that change here, for the worker and Librarian prompts only, and update the module docstring. Don't
     add a second copy of the check.
3. In `CLAUDE.md`, "Cloud Session Constraints", add a bullet saying that cloud sessions open PRs as drafts by default,
   so prompts that want a PR ready for review must say so and pass `draft=false`. Update "three ways" to match.
4. In `docs/setup/librarian-scheduled-task-setup.md`, "Trigger a manual run", say that the PR is opened ready for review.

### Acceptance Criteria

- The PR command in `minordomo-librarian/system-prompt.md` passes `--field draft=false`, and its output shows the PR's
  number, draft state and URL.
- The step says that the PR must not be a draft, that this overrides session defaults, and what to do if the response
  shows a draft.
- `python3 test/validate-prompts.py` passes, and fails if `--field draft=false` is removed from the Librarian prompt or
  any already required phrase is removed from its prompt.
- `CLAUDE.md` and `docs/setup/librarian-scheduled-task-setup.md` describe the draft default and the Librarian's PR state.
- `shared/ensure-epic-pr.sh` is unchanged.
- `make test` passes.
