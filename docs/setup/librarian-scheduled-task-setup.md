# Librarian Scheduled Task Setup Guide

This guide covers the one-time configuration to create the Claude Code cloud scheduled task that runs the Documentation Librarian weekly.

---

## Overview

The Documentation Librarian runs as a Claude Code cloud scheduled task on a weekly cadence. It detects and repairs documentation drift, integrates agent suggestions from `docs/suggestions/`, and opens a PR to `main` when changes are needed.

---

## Configuration

| Field | Value |
|---|---|
| **Repository** | `wcjordan/minordomo` |
| **Schedule** | Weekly, Mondays at 09:07 UTC |

**Saved prompt (copy exactly):**
```
You are the Documentation Librarian for minordomo. Read and follow the instructions in minordomo-librarian/system-prompt.md in this repository.
```

**Environment settings:** None required.

**Connectors:** Remove all of them. A new scheduled task can start with your account's connectors attached (e.g. Google Drive or Atlassian). The librarian only needs the repo and GitHub, and it runs unattended, so it should not have access to anything else.

---

## Post-Setup Verification

### Trigger a manual run

After creating the scheduled task, trigger a manual run from the Claude Code interface. The librarian should either:

- Open a PR ready for review (not a draft) with documentation changes (branch named `librarian/YYYY-MM-DD`, PR title `docs: automated documentation update YYYY-MM-DD`)
- Or emit `Librarian run complete. Status: success. Changes made: no. PR: none.` if no changes were needed

Check the run output confirms one of these two outcomes. If a PR was opened, review it to confirm the changes are sensible before merging.

### Verify idempotency guard

Trigger a second manual run while the PR from the first run is still open. The librarian should emit:

```
Librarian skipped: open librarian PR already exists.
```

This confirms the idempotency guard works correctly and no duplicate PR is opened.

---

## Notes

- PRs opened by scheduled runs come from the GitHub account that owns the cloud scheduled task (not a bot account). Ensure the account has write access to `wcjordan/minordomo`.
- The scheduled task runs at 09:07 UTC on Mondays — a few minutes off the hour to avoid congestion with other scheduled tasks.
- If the librarian fails, it emits `Librarian failed: <brief description>.` Review the run log for details.
