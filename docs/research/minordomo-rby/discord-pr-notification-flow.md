# Discord PR Notification Flow

## Problem

Discord currently receives two notifications per PR:
1. **"New PR opened: <url>"** — fired when a draft PR is first created by `publish-stage.sh` (in the worker job)
2. **"PR ready for review: <url>"** — fired when Majordomo Step 9 finalizes the PR (marks it ready)

The issue asks to eliminate the first notification and only notify when the PR is ready for review.

## Flow Traced

### Draft PR Creation (Worker job)
1. `shared/agent-pipeline.Jenkinsfile` runs the worker
2. Worker commits code; `shared/publish-stage.sh` is called
3. `publish-stage.sh` calls `shared/ensure-epic-pr.sh` to open (or find) the epic's draft PR
4. `publish-stage.sh` emits a run-log JSON with `"pr_url": "<url>"` in the `publish_stage` step
5. `notify-pr-discord.js` reads the run log, finds `pr_url`, sends "New PR opened: <url>"

### PR Finalization (Majordomo job)
1. Majordomo Step 9 (`check_story_completion`) calls `shared/finalize-epic-pr.sh`
2. `finalize-epic-pr.sh` outputs either:
   - `ready <url>` if the draft PR exists and was marked ready
   - `opened <url>` if no PR existed and a new one was created (not a draft)
3. Majordomo tracks URLs in `ready_pr_urls` or `opened_pr_urls`
4. Step log emits `"ready_pr_urls": [...]` and `"pr_urls": [<opened_pr_urls>]`
5. `notify-pr-discord.js` reads the run log:
   - `pr_urls` → "New PR opened: <url>"
   - `ready_pr_urls` → "PR ready for review: <url>"

## Files Involved

- `shared/notify-pr-discord.js` — reads run logs, sends Discord messages
- `shared/publish-stage.sh` — emits `pr_url` in run log
- `shared/finalize-epic-pr.sh` — outputs `ready <url>` or `opened <url>`
- `majordomo/system-prompt.md` — Step 9 instructions for tracking `opened_pr_urls`/`ready_pr_urls`
- `test/bats/notify-pr-discord.bats` — tests for the notification script
- `test/bats/finalize-epic-pr.bats` — tests for finalize-epic-pr.sh

## Proposed Fix

**Three-part change:**

1. **`shared/notify-pr-discord.js`**: Stop processing `pr_url`/`pr_urls` for Discord notifications. Only send "PR ready for review" for `ready_pr_urls`. The `pr_url` field (from `publish-stage.sh`) was the source of the "draft opened" notification.

2. **`shared/finalize-epic-pr.sh`**: Change `echo "opened ${URL}"` to `echo "ready ${URL}"` since a PR created by finalize is immediately ready for review (not a draft). This ensures the "new PR, never had a draft" edge case still sends "PR ready for review".

3. **`majordomo/system-prompt.md`**: Remove `opened_pr_urls` tracking (it's no longer needed). Instruct Majordomo to always append the URL to `ready_pr_urls` regardless of `opened`/`ready` output from `finalize-epic-pr.sh`. Update the step log format to remove `pr_urls` field.

4. **Tests**: Update `notify-pr-discord.bats` and `finalize-epic-pr.bats` to match the new behavior.

## Notes

- `pr_url`/`pr_urls` fields remain in run logs (from `publish-stage.sh`) — they're used for idempotency/deduplication logic in the script and are harmless to leave in. Only the Discord notification for them is removed.
- The `check-run-errors.py` script does NOT reference `pr_url`/`pr_urls` fields, so no changes needed there.
- The `opened_pr_urls` → `pr_urls` → `"New PR opened"` path in Majordomo is used only when `finalize-epic-pr.sh` creates a fresh non-draft PR (edge case where no draft was created). By changing `finalize-epic-pr.sh` to output `ready` always, this path is eliminated cleanly.
