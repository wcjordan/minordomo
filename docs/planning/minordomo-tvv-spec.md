# Implementation Plan: Run the Librarian as a Weekly Claude Code Scheduled Task

GH Issue: https://github.com/wcjordan/minordomo/issues/438

## Context

The librarian has never run because its Jenkins job must be manually created and was never created. This epic moves it to a Claude Code cloud scheduled task (weekly cadence) and removes the Jenkins plumbing.

The system prompt stays in the repo (`minordomo-librarian/system-prompt.md`), so schedule changes go through normal PRs. The saved cloud prompt is intentionally short and delegates to it.

**Deny rules decision:** No additional deny rules needed. The repo's `main` branch already requires a PR and blocks force-push at the GitHub level. The librarian creates one branch and one PR; there is no `bd` usage and no deployment actions.

**Token usage / error-checking:** `shared/report-token-usage.py` and `shared/check-run-errors.py` are called by the Jenkinsfile only. After deleting the Jenkinsfile, there is no post-processing of the librarian's output. The JSON run log format is replaced with a short plain-text summary — nothing reads the JSON in the cloud path.

---

## Stage 1: Update librarian system prompt for cloud sessions

### Description

Rewrite `minordomo-librarian/system-prompt.md` so it works correctly in a Claude Code cloud session:

1. **Remove Jenkins/CI references** from the Environment section: drop mention of `claude -p`, `GH_TOKEN env var`, and `gh auth setup-git`. Cloud sessions authenticate to GitHub automatically.

2. **Replace `gh pr list` with a `gh api` REST call.** The idempotency check becomes:
   ```bash
   gh api repos/wcjordan/minordomo/pulls \
     --jq '[.[] | select(.base.ref == "main" and .state == "open" and (.head.ref | startswith("librarian/")))] | length'
   ```

3. **Replace `gh pr create` with a `gh api` REST call.** The PR-open step in Step 4 becomes:
   ```bash
   DATE=$(date -u +%Y-%m-%d)
   gh api repos/wcjordan/minordomo/pulls \
     --method POST \
     --field title="docs: automated documentation update ${DATE}" \
     --field body="<summary>" \
     --field head="librarian/${DATE}" \
     --field base="main"
   ```

4. **Add an explicit note** at the top of Step 4 that the branch must be named `librarian/YYYY-MM-DD` and that this overrides any cloud session default (`claude/` prefix).

5. **Replace the JSON run log** with a short plain-text summary at the end. The JSON format was read by `shared/check-run-errors.py` (Jenkins only). In cloud sessions nothing reads it, so a brief human-readable summary is correct. Format:
   ```
   Librarian run complete.
   Status: success
   Changes made: yes/no
   PR: <url or "none">
   ```
   On skip (open PR already exists), emit: `Librarian skipped: open librarian PR already exists.`
   On error, emit: `Librarian failed: <brief description>.`

### Acceptance Criteria
- `minordomo-librarian/system-prompt.md` contains no references to Jenkins, `claude -p`, `GH_TOKEN`, or `gh auth setup-git`
- The idempotency check uses `gh api` (not `gh pr list`)
- The PR creation step uses `gh api` (not `gh pr create`)
- Step 4 explicitly names the branch as `librarian/YYYY-MM-DD`
- The run log section is replaced with a short plain-text summary
- `make test` passes

---

## Stage 2: Delete Jenkinsfile, fix hooks, and update validate-prompts

### Description

Remove the Jenkins infrastructure and fix the `bd` hook issue:

1. **Delete `minordomo-librarian/Jenkinsfile`.** The librarian is now run as a Claude Code cloud scheduled task.

2. **Fix `.claude/settings.json` hooks** so that `bd prime` failures don't break or distract a cloud session where `bd` is not installed. Change both hook commands from:
   ```
   "command": "bd prime"
   ```
   to:
   ```
   "command": "command -v bd >/dev/null 2>&1 && bd prime || true"
   ```
   This silently skips `bd prime` when `bd` is absent.

3. **Update `test/validate-prompts.py`**: remove `"minordomo-librarian"` from the `VALID_JOB_NAMES` set. After the Jenkinsfile is deleted, that Jenkins job no longer exists. (The `minordomo-librarian/` entry in `REPO_DIRS` remains — the directory itself still exists.)

4. Run `make test` to confirm everything passes.

### Acceptance Criteria
- `minordomo-librarian/Jenkinsfile` does not exist
- `.claude/settings.json` hooks use `command -v bd >/dev/null 2>&1 && bd prime || true`
- `test/validate-prompts.py` no longer lists `minordomo-librarian` in `VALID_JOB_NAMES`
- `make test` passes

---

## Stage 3: Setup doc and documentation updates

### Description

Add the setup doc and update all documentation that describes the librarian as a daily Jenkins job.

1. **Add `docs/setup/librarian-scheduled-task-setup.md`** with the exact information needed to create the Claude Code cloud scheduled task (without reading any other file):
   - **Repository:** `wcjordan/minordomo`
   - **Schedule:** Weekly, Mondays at 09:07 UTC (a few minutes off the hour to avoid congestion)
   - **Saved prompt (copy exactly):**
     ```
     You are the Documentation Librarian for minordomo. Read and follow the instructions in minordomo-librarian/system-prompt.md in this repository.
     ```
   - **Environment settings:** None required; the repo's `.claude/settings.json` hooks handle `bd` gracefully (they skip when `bd` is not installed)
   - **Post-setup verification:** how to trigger a manual run and confirm it either opens a correct docs PR or reports nothing needed changing; how to verify the second-run idempotency guard works
   - **Note:** PRs opened by scheduled runs come from the GitHub account that owns the cloud scheduled task (not a bot account)

2. **Update `docs/GETTING_AROUND.md`:**
   - In the repo structure section: replace the `minordomo-librarian/Jenkinsfile — Librarian job (daily cron, 60 min timeout)` entry with `minordomo-librarian/system-prompt.md — Librarian agent instructions (runs as a weekly Claude Code scheduled task)`
   - In the System Capabilities table: change `Documentation Librarian` description from "Daily cron job" to "Weekly Claude Code scheduled task"

3. **Update `docs/agent-workflow-spec.md`** (`Documentation Librarian` section): replace the Jenkins pipeline description with a description of the Claude Code cloud scheduled task. Same behavior (drift detection, suggestions integration, single PR) but weekly cadence and no Jenkins.

4. **Update `minordomo-plan/system-prompt.md` and `minordomo-step/system-prompt.md`**: change "its next daily run" to "its next weekly run" in the suggestion-writing section of both files.

5. Run `make test` to confirm everything passes.

### Acceptance Criteria
- `docs/setup/librarian-scheduled-task-setup.md` exists and contains the exact saved prompt text, repo, schedule (weekly, Mondays 09:07 UTC), and post-setup verification steps
- No Jenkins references remain in `docs/GETTING_AROUND.md`, `docs/agent-workflow-spec.md`, or the librarian's prompt
- `minordomo-plan/system-prompt.md` and `minordomo-step/system-prompt.md` say "weekly" not "daily" for the librarian
- `make test` passes
