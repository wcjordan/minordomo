# Librarian PR draft state

## Cause

- The Librarian opens its PR itself, in a cloud session, with the `gh api` command in Step 4.5 of
  `minordomo-librarian/system-prompt.md`. The command doesn't pass `draft`, and the prompt doesn't say which state is
  wanted. Cloud sessions are told by default to create PRs as drafts.
- PRs #447 and #449 each have a `ready_for_review` event by wcjordan, which confirms they were opened as drafts.
- The PR is opened after all the work is committed and pushed, so there is no reason for it to start as a draft.

## API facts

- `gh api --field` is the long form of `-F`, so `--field draft=false` sends a boolean. `-f` / `--raw-field` would send
  the string `"false"`. The Librarian's command already uses `--field` throughout.
- The command's `--jq '.html_url'` hides the `draft` value in the response, so checking it needs a different filter.
- REST can't change `draft` on an existing PR. Cloud sessions provide
  `POST repos/{owner}/{repo}/pulls/{n}/ccr/ready_for_review` for this. It was not called during planning.

## Overlap with #472

#472 makes the same fix for plan PRs. Its plan (PR #477) is merged to its feature branch, but it was not implemented on
`main` when this was written. It also extends the required-phrase check in `test/validate-prompts.py` from the worker
prompt to a mapping of prompt to phrases. Whichever epic is implemented second only needs to add an entry.

## Effects elsewhere

- The Librarian's idempotency check looks at open PRs, drafts included, so it behaves the same.
- No Jenkins job or Discord message depends on the state of Librarian PRs.
- The Librarian reads its prompt from the repo checkout, so the fix applies from the first run after the merge. The
  saved prompt of the scheduled task doesn't change.
