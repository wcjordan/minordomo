# Plan: don't post to discord for new PR opened

GH Issue: https://github.com/wcjordan/minordomo/issues/432

## Background

Discord currently receives two notifications per PR:
1. "New PR opened: <url>" — when the worker's `publish-stage.sh` creates the draft PR
2. "PR ready for review: <url>" — when Majordomo Step 9 finalizes and marks it ready

The user wants only the second notification. The first fires too early (the PR is a draft and not yet ready for review).

## Stage 1: Suppress draft-PR Discord notification and simplify PR-URL handling

### Description

Three coordinated changes remove the "New PR opened" Discord notification:

1. **`shared/notify-pr-discord.js`**: Stop processing `pr_url` / `pr_urls` fields for Discord messages. Remove the `prUrlSet` collection and the "New PR opened" message loop. Only the `readyUrlSet` / "PR ready for review" path remains.

   The `pr_url` field that `publish-stage.sh` emits in its run log becomes inert (kept for context, not removed from the script — it documents which PR was opened on this stage run).

2. **`shared/finalize-epic-pr.sh`**: Change the output for the "no existing PR" case from `echo "opened ${URL}"` to `echo "ready ${URL}"`. A PR created by `finalize-epic-pr.sh` is opened without `--draft` so it is immediately ready for review — `ready` is the accurate label for it.

3. **`majordomo/system-prompt.md`** (Step 9 — `check_story_completion`):
   - Remove `opened_pr_urls = []` from the Initialize line
   - Change the instruction on routing `finalize-epic-pr.sh` output: append the URL to `ready_pr_urls` regardless of whether it outputs `ready <url>` or `opened <url>` (the latter is now unreachable but guarding against it costs nothing)
   - Remove `"pr_urls": <opened_pr_urls>` from the step-log format and example; keep `"ready_pr_urls": <ready_pr_urls>`

4. **`test/bats/notify-pr-discord.bats`**:
   - Remove the tests that assert "New PR opened" is sent for `pr_url` and `pr_urls`
   - Add a negative test: a run log containing only `pr_url` must produce zero Discord messages
   - Update the multi-stage test to also confirm no "New PR opened" messages
   - Keep all tests for `ready_pr_urls` → "PR ready for review" unchanged

5. **`test/bats/finalize-epic-pr.bats`**:
   - Update the "no PR: opens one that is not a draft" test to expect `ready https://new` instead of `opened https://new`

### Acceptance Criteria
- Running `make test` passes with no failures
- A run log containing only `pr_url` produces no Discord message (new negative test)
- A run log containing only `ready_pr_urls` still produces "PR ready for review: <url>"
- `finalize-epic-pr.sh` outputs `ready <url>` for all success cases (draft→ready and new PR)
- `majordomo/system-prompt.md` no longer references `opened_pr_urls` or `pr_urls` in Step 9
