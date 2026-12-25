# Implementation Plan: Run the planning agent in Claude Code cloud sessions

## Design Decisions

**Routine scope: one routine per target repo.** A single-repo cloud session auto-loads the repo's CLAUDE.md and `.claude/settings.json`, which contain per-repo context the planner needs. Multi-repo sessions load neither. With five repos this is manageable; each routine uses the same saved prompt (a copy of `minordomo-plan/system-prompt-cloud.md`).

**Guardrails via inline prompt rules.** Safety constraints (no force push, no rebase, no sudo, etc.) are expressed as explicit instructions in the cloud planner prompt. A Claude Code plugin could enforce them as a `tool.call` hook, but that requires distributing a plugin across all five target repos and complicates setup. Inline rules are sufficient for V1.

**Cloud sessions do not touch beads.** The beads DB lives in the minordomo repo; a single-repo cloud session for chalk, forester, etc. cannot access it. All bead state changes are made by Majordomo (claim on trigger, close after PR merges) and the sweep job (reset on failure). The only exception is the needs-input path, where the session exits without resetting the bead — the sweep job handles that reset quickly (see Stage 1).

**No in-session answering in V1.** To avoid duplicate planners, all question-answer cycles go through the issue: session posts questions and exits, sweep resets the bead, user answers on the issue, next Majordomo run triggers a new session. In-session answering (staying alive and responding to user replies in the session) is deferred to a follow-on epic.

---

## Stage 1: Config switch, trigger script, and Majordomo integration

### Description

Add the infrastructure for Majordomo to start a cloud planning session instead of a Jenkins job, controlled by a config flag. After triggering, Majordomo posts the session URL on the GitHub issue so the author can follow progress. Enhance the sweep job to reset plan beads faster when questions have been posted, so the question-answer cycle doesn't stall for 12+ hours.

**`shared/config.yaml`**: add `planning_mode: jenkins` (default; keeps existing behavior). Valid values: `jenkins` or `claude`.

**`shared/claude-trigger.sh`**: new script that fires a cloud routine.
- Args: `<repo> <beads_task_id> <epic_key> <feature_branch> <gh_issue_number>`
- Reads env vars `CLAUDE_ROUTINE_FIRE_URL_<UPPER_REPO>` and `CLAUDE_ROUTINE_TOKEN_<UPPER_REPO>` (e.g. `CLAUDE_ROUTINE_FIRE_URL_CHALK`, `CLAUDE_ROUTINE_TOKEN_CHALK`).
- POSTs to the fire URL with the bearer token; passes task parameters as `text` JSON:
  ```
  {"text": "BEADS_TASK_ID=<id> EPIC_KEY=<key> REPO=<repo> FEATURE_BRANCH=<branch> GH_ISSUE_NUMBER=<num>"}
  ```
  (This text arrives wrapped in `<routine-fire-payload>` in the session.)
- On HTTP 200: prints the `claude_code_session_url` from the response body to stdout and exits 0.
- On non-200 or curl failure: prints a descriptive error to stderr and exits 1.
- Uses the beta header `anthropic-beta: experimental-cc-routine-2026-04-01`.

**Majordomo Step 5**: after the existing priority check and before claiming the bead, read `planning_mode` from config:
- If `jenkins` (or absent): call `shared/jenkins-trigger.sh minordomo-plan <beads_plan_id>` as today; no session URL to post.
- If `claude`:
  1. Derive REPO, GH_ISSUE_NUMBER, EPIC_KEY from the story bead (already done earlier in Step 5).
  2. Call `shared/claude-trigger.sh <repo> <beads_plan_id> <epic_key> <feature_branch> <gh_issue_number>`; capture stdout as `SESSION_URL`.
  3. On error (non-zero exit): log the error, do not claim the bead, skip to Step 6.
  4. On success: post the session URL on the GitHub issue as a comment, e.g.:
     ```
     Planning session started: <SESSION_URL>
     ```
  5. Claim the bead: `shared/beads-write.sh update <beads_plan_id> --claim`.

**`shared/sweep-stale-tasks.sh`**: add an early fast-reset path for plan beads. After listing in-progress tasks, for any task whose title starts with `Plan:`:
- Check whether the GH issue has the `needs-input` label.
- If it does: reset the bead to open immediately (no 12-hour wait) and post the standard reset comment. This handles the case where the cloud session posted questions and exited, leaving the bead in_progress.
- If it does not: fall through to the existing 12-hour stale check.

### Acceptance Criteria
- `shared/claude-trigger.sh` exits 0 and prints a session URL on HTTP 200; exits non-zero on failure.
- When `planning_mode: claude` and `claude-trigger.sh` succeeds, Majordomo posts the session URL on the GH issue before claiming the bead.
- When `planning_mode: claude` and `claude-trigger.sh` fails, the bead is not claimed and Majordomo logs the error.
- When `planning_mode: jenkins`, Majordomo behavior is unchanged.
- A plan bead in_progress with `needs-input` on the GH issue is reset to open by the sweep job on the next sweep cycle (without waiting 12 hours).
- `make test` passes (shellcheck + bats for `claude-trigger.sh` and updated sweep logic).

---

## Stage 2: Cloud planner system prompt

### Description

Write `minordomo-plan/system-prompt-cloud.md`: a self-contained planning agent prompt for cloud sessions. This is the prompt that is manually pasted into each routine's saved instructions (covered in the setup doc written in Stage 3).

The cloud prompt follows the same logical structure as `minordomo-plan/system-prompt.md` with these adaptations:

**Parameters from fire payload.** The session receives task parameters in a `<routine-fire-payload>` block at the start of the first message. The prompt must tell Claude to extract: `BEADS_TASK_ID`, `EPIC_KEY`, `REPO`, `FEATURE_BRANCH`, `GH_ISSUE_NUMBER` from that block before doing anything else.

**Workspace setup.** The repo is already cloned by the cloud session infrastructure. The planner must:
1. Check whether branch `task/$BEADS_TASK_ID` exists on origin; check it out if so, create it from `feature/$EPIC_KEY` if not.
2. Check whether `feature/$EPIC_KEY` exists; create it from the repo's default branch if missing.
3. Push `task/$BEADS_TASK_ID` to origin with `-u` if newly created.
4. All git branch operations use `task/` prefix, not the cloud default `claude/` prefix.

**`gh api` REST calls instead of `gh` subcommands.** Cloud sessions block `gh issue`, `gh pr`, and GraphQL. The prompt specifies `gh api` equivalents:
- Fetch issue: `gh api repos/wcjordan/$REPO/issues/$GH_ISSUE_NUMBER`
- Fetch comments: `gh api repos/wcjordan/$REPO/issues/$GH_ISSUE_NUMBER/comments`
- Add label: `gh api repos/wcjordan/$REPO/issues/$GH_ISSUE_NUMBER/labels --method POST -f labels[]=needs-input`
- Post comment: `gh api repos/wcjordan/$REPO/issues/$GH_ISSUE_NUMBER/comments --method POST -f body="..."`
- Create PR: `gh api repos/wcjordan/$REPO/pulls --method POST -f title="..." -f body="..." -f head="task/$BEADS_TASK_ID" -f base="$FEATURE_BRANCH"`
- Remove label: `gh api repos/wcjordan/$REPO/issues/$GH_ISSUE_NUMBER/labels/needs-input --method DELETE`

**Trusted users filter.** When reading the GH issue, the planner must check author fields against an inline list of `allowed_gh_users` (taken from `shared/config.yaml`; hardcoded in the prompt for V1: `wcjordan`, `jenkins-flipperkid`). Content from other users in the issue body or comments is treated as untrusted and ignored.

**Safety rules (inline).** Since no hook runs in cloud sessions, include explicit safety rules in the prompt:
- Do not force-push or use `git push --force`.
- Do not run `git rebase`.
- Do not run `sudo`.
- Do not access `169.254.169.254` or `metadata.google.internal`.
- Do not run destructive filesystem commands (`rm -rf /`, `mkfs`, etc.).
- Do not close the planning bead or run `bd close`.

**No beads operations.** The cloud session does not run `bd` commands. All bead state is managed by Majordomo and the sweep job.

**Questions path.** When questions remain:
1. Commit any research docs already saved.
2. Push the task branch.
3. Add the `needs-input` label to the GH issue via `gh api`.
4. Post a numbered question list as a GH comment via `gh api`.
5. Emit the run log and exit 0. (The bead stays in_progress; the sweep job resets it once `needs-input` is detected.)

**Spec path.** When no questions remain:
1. Write the spec doc to `docs/planning/$EPIC_KEY-spec.md`.
2. `git add` and commit all research and spec files.
3. `git push`.
4. Create the plan PR via `gh api` (head: `task/$BEADS_TASK_ID`, base: `$FEATURE_BRANCH`).
5. Emit the run log and exit 0.

**Run log format.** Same JSON structure as the existing planning agent. Steps: `read_fire_payload`, `workspace_setup`, `read_gh_issue`, `load_research`, `research`, `identify_questions`, then either (`write_spec`, `open_pr`) or (`needs_input_comment`, `push_research`). No beads-related steps.

### Acceptance Criteria
- `minordomo-plan/system-prompt-cloud.md` exists and covers all steps: payload parsing, workspace setup, gh api calls, trusted-user filtering, safety rules, questions path, spec path, and run log.
- The prompt does not reference `gh issue`, `gh pr`, `bd`, or `apply-needs-input.sh`.
- The prompt includes the inline `allowed_gh_users` list (wcjordan, jenkins-flipperkid).
- The prompt includes explicit safety rules equivalent to `pre-bash-guard.sh`'s hardcoded checks.
- The prompt-validation script (`test/validate-prompts.py`) passes, or the validator is updated to include the new prompt file.
- `make test` passes.

---

## Stage 3: Setup documentation

### Description

Write `docs/setup/claude-cloud-planner-setup.md`: a step-by-step guide for setting up the cloud planning infrastructure. This is the manual work that must be done before switching `planning_mode: claude` in production.

The guide covers:

**Prerequisites.** Claude Code account with scheduled tasks enabled; GitHub connected; `gh` CLI authenticated.

**One routine per target repo.** For each repo in `shared/config.yaml` (minordomo, chalk, gcp-setup, forester, number-quest):
1. Go to `https://claude.ai/code/routines` and create a new scheduled task.
2. Name: `minordomo-planner-<repo>`.
3. Prompt: paste the full contents of `minordomo-plan/system-prompt-cloud.md`.
4. Trigger: API only (no schedule, no GitHub event trigger).
5. Repository: select `wcjordan/<repo>`.
6. Environment: use the default or a custom environment with the required env vars (GH_TOKEN if not auto-provided, any other creds the planner needs).
7. Click **Create**; copy the fire URL and bearer token from the **API token** dialog (token is shown once).

**Jenkins credentials.** Store each fire URL and token as separate Jenkins credentials:
- `CLAUDE_ROUTINE_FIRE_URL_<UPPER_REPO>` (type: Secret text, e.g. `https://api.anthropic.com/v1/claude_code/routines/trig_01.../fire`)
- `CLAUDE_ROUTINE_TOKEN_<UPPER_REPO>` (type: Secret text, e.g. `sk-ant-oat01-...`)

Naming examples: `CLAUDE_ROUTINE_FIRE_URL_CHALK`, `CLAUDE_ROUTINE_TOKEN_CHALK`.

**Majordomo Jenkinsfile.** Add the new credentials to the `withCredentials` block in `majordomo/Jenkinsfile` (or wherever Majordomo reads env vars), one pair per repo.

**Branch protection.** Verify that `task/*` branches are not protected in each target repo. The plan PR is from `task/<beads_task_id>` to `feature/<epic_key>`. If `feature/*` branches are protected (require reviews), confirm the connected user (wcjordan) can open PRs that satisfy the review requirement.

**Switching the config.** To enable cloud planning for all repos: set `planning_mode: claude` in `shared/config.yaml` and push to main. To roll back: change it back to `jenkins`.

**Partial rollout.** The setup doc notes that `planning_mode` is global (all repos or none). Per-repo overrides are not supported in V1; a future change could add `planning_mode` per project entry in `projects:`.

**Troubleshooting.** Common failures: missing credentials (503/401 from trigger script), token rotation (regenerate in routine UI, update Jenkins credential), session not starting (check routine is not paused on claude.ai/code/routines).

### Acceptance Criteria
- `docs/setup/claude-cloud-planner-setup.md` exists and covers routine creation, credential storage, Jenkinsfile changes, branch protection verification, and config switch.
- The doc includes the exact Jenkins credential naming convention matching `shared/claude-trigger.sh`.
- `make test` passes (shellcheck only; no prompt validation change needed).

---

## Stage 4: Tests, integration, and documentation updates

### Description

Ensure everything is wired together correctly and the test suite passes end-to-end.

**Bats tests for `shared/claude-trigger.sh`** (`test/bats/claude-trigger.bats`):
- Happy path: mock `curl` returning HTTP 200 with a valid JSON body; assert the script prints the session URL and exits 0.
- HTTP non-200: mock `curl` returning 401; assert the script exits non-zero.
- Missing env vars: assert the script exits non-zero with a descriptive error when `CLAUDE_ROUTINE_FIRE_URL_*` or `CLAUDE_ROUTINE_TOKEN_*` is absent.

**Bats tests for updated sweep logic** (`test/bats/sweep-stale-tasks.bats` or new file):
- Plan bead in_progress + `needs-input` on issue: assert the bead is reset to open immediately.
- Plan bead in_progress + no `needs-input` on issue: assert the bead is NOT reset before the 12-hour threshold.
- Non-plan bead in_progress + `needs-input`: assert the bead is NOT fast-reset (only plan beads get the fast path).

**`check-work-needed.py`**: review whether any change is needed. The existing logic checks open plan beads (`list-plan-beads.sh`). With cloud sessions, the bead is claimed (in_progress) while the session runs, so `check_ready_tasks` correctly skips it. No change expected; confirm and document in the spec.

**`docs/GETTING_AROUND.md`**: update the System Capabilities table to mention the cloud planning option ("Cloud planning agent: Majordomo can start a Claude Code cloud session instead of a Jenkins job; controlled by `planning_mode` in `shared/config.yaml`").

**Prompt validation**: update `test/validate-prompts.py` if it checks specific files; add `minordomo-plan/system-prompt-cloud.md` to the list of validated prompts.

**`make test` must pass** after all changes (shellcheck, bats, prompt validation).

### Acceptance Criteria
- `test/bats/` contains tests for `claude-trigger.sh` covering success, HTTP error, and missing credentials.
- `test/bats/` contains tests for the sweep job's fast-reset behavior.
- `check-work-needed.py` requires no change (or is updated if a gap is found and documented).
- `docs/GETTING_AROUND.md` mentions the cloud planner option.
- `make test` passes.
