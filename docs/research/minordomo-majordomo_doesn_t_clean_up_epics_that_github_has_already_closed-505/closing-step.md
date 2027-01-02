# How epics are closed today

Checked on 2027-01-02 against `main` at `8ee09bf`.

## Call path

`step_close_completed_epics` (`shared/majordomo.py`), for each repo:

1. `gh-list-epics.sh <repo> state:awaiting-final-review`: lists open issues only (`state=open` is hard-coded).
2. `epic-pr-state.sh`: skips the epic unless the state is `merged`.
3. PATCHes the issue to closed.
4. Removes the label.
5. `delete-epic-branches.sh`: a non-zero exit is only a warning.

`run-finalizer.py` puts `Resolves: <issue URL>` in the PR, so the issue is already closed by the next run and step 1 misses it.

`step_check_story_completion` and every other caller of `gh-list-epics.sh` (`gh-list-impl-ready.sh`,
`requeue-planning.sh`, `advance-finished-epics.sh`) must keep seeing open issues only.

## `delete-epic-branches.sh` hides its failures

Changing only the order in `majordomo.py` would not give retries, because the script always exits 0:

- `delete_ref` prints a warning and returns 0 when a deletion fails.
- A failed listing of `claude/` branches is discarded (`2>/dev/null || true`), which looks the same as "no branches".
- Any output containing `404` or `422` counts as "already gone". GitHub also uses 422 for other refusals, such as a
  ruleset violation, and the numbers could come from elsewhere in the message. For a missing ref, GitHub's message is
  `Reference does not exist`. (`test/fixtures/fake-gh.py` returns that message with 404; GitHub uses 422.)

## The feature branch must be deleted last

`resolve-epic-key.sh` looks for an `epic-key:` label, then an existing `feature/` branch, then derives the key from
the title. If the issue was renamed, the feature branch is the only record of the key. If it were deleted first and
a `claude/` deletion then failed, the retry would derive a different key, find no merged PR, and never finish.

## Backlog and GitHub calls

`minordomo` has 14 closed issues with the label: 446, 457, 458, 459, 461, 464, 468, 472, 474, 478, 483, 489, 495, 499.
Each one's key, resolved by the current script, matches the head branch of a merged PR, so all will be cleaned up.
Only #499 still has branches.

Calls per closed epic:

| Call | Count |
|---|---|
| `resolve-epic-key.sh` (issue, feature refs) | 2 |
| `epic-pr-state.sh` (`gh pr list`, GraphQL) | 1 |
| List `claude/` refs | 1 |
| Delete refs | 1 + number of `claude/` branches |
| Remove label | 1 |

That is 6 plus the number of work branches: about 85 calls for this repo's first run, against a limit of at least
5,000 an hour. Later runs cost 3 calls for each closed epic that keeps the label because its PR was not merged.

The other repos (`chalk`, `gcp-setup`, `number-quest`) could not be read from the planning session, so their counts are
unknown. Keys are resolved one at a time inside a single `gh-list-epics.sh` call, which `run_script` stops after 120s
by default. A longer timeout for this one call avoids failing on a large backlog. If it did time out, no epic in that
repo would be cleaned up, and every later run would time out too.

## Ruleset

`feature-branch-protection` covers `refs/heads/feature/**/*`, including deletions. Its only bypass actor is the
pipeline's GitHub App, which is what Majordomo runs as. `delete_branch_on_merge` is on, but did not delete #499's branch.
