# Clean up epics that GitHub has already closed

Issue: #505. Research: `docs/research/minordomo-majordomo_doesn_t_clean_up_epics_that_github_has_already_closed-505/closing-step.md`

## Approach

- `gh-list-epics.sh` gets an optional third argument for the issue state, defaulting to `open`. Only the closing step passes `all`.
- The closing step deletes branches **before** removing the label. The label then marks an epic as not yet cleaned up, so a failed deletion is retried with no extra state.
- `delete-epic-branches.sh` reports failures, and deletes the feature branch last, because that branch may be the only record of the epic's key.
- A failed deletion is an error in the run log, like the step's other failures, so the Majordomo build fails. A deletion that keeps failing is therefore noticed. The remaining epics are still processed.
- Existing leftovers need no separate migration: the first run handles them.

Out of scope: `partial/` branches, and issues closed while in an earlier state such as `state:implementing`.

## Stage 1: Make delete-epic-branches.sh report failures

### Description

Change `shared/delete-epic-branches.sh`:

- List the `claude/<epic_key>-*` refs first, with `--paginate` and `per_page=100`. If the listing fails, print the error, delete nothing and exit 1.
- Delete each `claude/` ref. Keep going if one fails.
- Delete `feature/<epic_key>` last, and only if every `claude/` deletion succeeded. Add a comment saying why (see Approach).
- Treat a failed deletion as "already gone" only if the output contains `Reference does not exist`. Don't match on `404` or `422`: GitHub also returns 422 for other refusals, such as ruleset violations.
- Exit 1 if anything failed, with the reason on stderr. Update the header comment, which says failures are warnings only.

Change `test/fixtures/fake-gh.py` to return 422 rather than 404 for deleting a missing ref, as GitHub does. Add a way for a test to make the deletion of one ref fail with a 422 ruleset error, e.g. a `protected_refs` list in the repo's state, and describe it in the docstring.

`majordomo.py` does not change in this stage. It already turns a non-zero exit into a warning.

### Acceptance Criteria
- Exits 0 when all branches are deleted, when the feature branch is already gone, and when there are no branches
- Exits 1 with a message on stderr when the `claude/` listing fails, and no branch is deleted
- Exits 1 when a `claude/` deletion fails; other `claude/` branches are still deleted and the feature branch is kept
- Exits 1 when deleting the feature branch is refused with a 422 that is not `Reference does not exist`
- Running it again after the cause of a failure is gone deletes the remaining branches and exits 0
- `test/bats/delete-epic-branches.bats` covers each of these, and the dry run still deletes nothing
- `make test` passes

## Stage 2: Finish closed epics in Majordomo

### Description

**`shared/gh-list-epics.sh`**

- Usage becomes `gh-list-epics.sh <repo> <label> [open|closed|all]`, defaulting to `open`. Reject any other value with exit 2.
- Add a `state` field (`open` or `closed`) to each epic in the output. Update the header comment.
- Leave the existing filters (author, PRs, `backlog`, `skip`, `state:blocked-untrusted-edit`) as they are for all states.

**`step_close_completed_epics` in `shared/majordomo.py`**

- List epics with state `all`, and pass `timeout=300` for this call. It resolves each epic's key in turn, so a large backlog could exceed the 120s default and then fail on every run.
- Keep the check that the PR state is `merged`. Anything else counts as skipped and is left alone, whether the issue is open or closed.
- For a merged epic, do these in order, stopping at the first failure:
  1. Close the issue, only if its `state` is `open`.
  2. Run `delete-epic-branches.sh`. On a non-zero exit or timeout, record a `branch_delete_failed` error with `"retried on the next run"`, count the epic as skipped, and go on to the next epic.
  3. Remove `state:awaiting-final-review`.
- `epics_closed` counts every epic finished in the run, including those GitHub had already closed. In the printed line, and the dry-run line, distinguish `close` from `clean up` for issues that were already closed.
- Update the docstring, and add a comment that the label must be removed last because it is what makes a later run retry.

Don't change `step_check_story_completion` or any other caller of `gh-list-epics.sh`.

**Tests**

- `test/bats/majordomo-completion.bats`: replace "delete-epic-branches failure is a warning, not an error", which asserts the old behavior. Use the real `delete-epic-branches.sh` in at least the closed-issue and retry tests. `majordomo-helpers.bash` installs a mock by default, so remove the mock in those tests.
- `test/bats/epic-lookup.bats`: cover the new argument.

**Docs**

- `docs/WORKFLOWS.md`: the closing item under "When Majordomo Runs" (deletes the epic's `feature/` and `claude/` branches, then removes the label; also covers issues GitHub closed on merge; retried if a deletion fails), and the "Work branches" bullet (deleted once the epic PR is merged).
- `docs/agent-workflow-spec.md`: `close_completed_epics` in the run sequence.
- `docs/GETTING_AROUND.md`: the `gh-list-epics.sh` entry, which says it lists open epics.

### Acceptance Criteria
- An issue already closed when the step runs, whose PR was merged, has its `feature/<epic_key>` and `claude/<epic_key>-*` branches deleted and its label removed, with no PATCH sent to the issue
- An open issue whose PR was merged is still closed and cleaned up as before
- A closed issue with no PR, or whose PR was closed without merging, keeps its branches and label, and the run succeeds
- When a branch deletion fails, the label stays, the run log has a `branch_delete_failed` error, and other epics are still processed; a second run without the failure deletes the branches and removes the label
- A dry run with a closed, merged epic makes no writes
- `gh-list-epics.sh` with no third argument still lists only open issues, and rejects an unknown state with exit 2
- `check_story_completion` does not run the finalizer for a closed issue
- `make test` passes

## After merging

These need Majordomo to run on `main`, so the worker can't check them. On the next Majordomo run that is under the Claude usage limit (the closing step is skipped when over it):

- The `feature/` and `claude/` branches of #499 are gone.
- No closed issue in this repo with a merged epic PR still has `state:awaiting-final-review` (14 had it at planning time).
- The `close_completed_epics` step reports no errors for the other repos, whose backlogs could not be counted during planning.
