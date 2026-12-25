# Research: Run the Librarian as a Weekly Claude Code Scheduled Task

## Current State

- `minordomo-librarian/system-prompt.md`: the librarian's full instructions. References Jenkins environment (GH_TOKEN, `gh auth setup-git`), uses `gh pr list` / `gh pr create`, emits a JSON run log in a markdown code block.
- `minordomo-librarian/Jenkinsfile`: daily cron (`H H * * *`). Must be manually created in Jenkins. Runs `claude -p`, calls `shared/report-token-usage.py` and `shared/check-run-errors.py`.
- `.claude/settings.json`: hooks run `bd prime` on SessionStart and PreCompact. `bd` is not installed in cloud sessions; this will produce an error/distraction unless handled.
- `docs/GETTING_AROUND.md`: lists `minordomo-librarian/Jenkinsfile` with description "Librarian job (daily cron, 60 min timeout)". Also lists it in System Capabilities table.
- `docs/agent-workflow-spec.md`: "Documentation Librarian" section describes a Jenkins pipeline that runs daily.
- `test/validate-prompts.py`: includes `minordomo-librarian` in `VALID_JOB_NAMES` and `minordomo-librarian/` in `REPO_DIRS`.

## Key Findings

### gh pr commands blocked in cloud sessions
Cloud Claude Code sessions don't have the GitHub CLI's PR commands available via the same mechanism. The workaround specified in the issue: replace `gh pr list` and `gh pr create` with `gh api` REST calls.

Equivalents:
- `gh pr list --base main --state open --json headRefName --jq '[.[] | select(.headRefName | startswith("librarian/"))] | length'`
  → `gh api repos/wcjordan/minordomo/pulls --jq '[.[] | select(.base.ref == "main" and .state == "open" and (.head.ref | startswith("librarian/")))] | length'`
- `gh pr create --base main --title "..." --body "..."`
  → `gh api repos/wcjordan/minordomo/pulls --method POST --field title="..." --field body="..." --field head="librarian/YYYY-MM-DD" --field base="main"`

### bd prime hook issue
`.claude/settings.json` has SessionStart and PreCompact hooks that run `bd prime`. In cloud sessions, `bd` is not installed, so this will fail and may print errors or block. Fix: change the hook command to `bd prime 2>/dev/null || true` (or similar) so it silently succeeds when `bd` is absent.

### JSON run log
The librarian's JSON run log is consumed by `shared/check-run-errors.py` (called in the Jenkinsfile). After moving to Claude Code cloud, there's no such post-processing. The issue says to replace it with a short text summary. We should do this.

### cloud branch default
Cloud sessions may default to pushing to `claude/<session>` branches. The system prompt already says `git checkout -b "librarian/$(date -u +%Y-%m-%d)"` but should state this explicitly (not leave it implicit or rely on git config).

### validate-prompts.py
- `minordomo-librarian` in `VALID_JOB_NAMES`: after the Jenkinsfile is deleted and no prompt references this job name, it can be removed (no functional impact but keeps the validator accurate).
- `minordomo-librarian/` in `REPO_DIRS`: the directory still exists after deletion of Jenkinsfile, so this entry is still valid.

## Changes Required

### Stage 1: Update system prompt for cloud sessions
- Remove Jenkins/`claude -p`/`GH_TOKEN` env section references.
- Replace `gh pr list` with `gh api` REST equivalent.
- Replace `gh pr create` with `gh api` REST equivalent.
- Add explicit note about branch naming (don't rely on cloud defaults).
- Replace JSON run log with short text summary.

### Stage 2: Infrastructure and documentation updates
- Delete `minordomo-librarian/Jenkinsfile`.
- Fix `.claude/settings.json` hooks to not error when `bd` isn't available.
- Add `docs/setup/librarian-scheduled-task-setup.md` with: exact prompt text, repo, schedule (weekly, a few minutes off the hour), environment settings.
- Update `docs/GETTING_AROUND.md`: repo structure table (remove Jenkinsfile entry, update capability description).
- Update `docs/agent-workflow-spec.md`: change "Documentation Librarian" section.
- Update `test/validate-prompts.py`: remove `minordomo-librarian` from `VALID_JOB_NAMES`.
