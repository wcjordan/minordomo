# CLAUDE.md

Guidelines and context for Claude agents and contributors working in this repo.

---

## What This Repo Is

**minordomo** is the automated development pipeline itself. Majordomo and its sub-agents live here. This repo is also one of the repos Majordomo manages.

See [`docs/GETTING_AROUND.md`](docs/GETTING_AROUND.md) for repo structure and stage overview. See [`docs/WORKFLOWS.md`](docs/WORKFLOWS.md) for branching model and task prioritization.

---

## Trust Model: Agent vs. Local Settings

`shared/agent-settings.json` is the Claude permissions template deployed into every agent container at runtime by `shared/setup-claude.sh`. It is **not** the settings for local development.

Local development uses `.claude/settings.local.json`.

**Agent permissions (from `shared/agent-settings.json`):**
- Allow: `Bash(*)`, `Read(*)`, `Edit(*)`, `Write(*)`, `mcp__atlassian__*`
- Deny: force pushes, `git commit --no-verify`, `git rebase`, `sudo`, `rm -rf /`, GCP metadata endpoint access
- Hook: `shared/pre-bash-guard.sh` runs before every Bash invocation as a secondary safety check

Jenkins agents run in ephemeral containers with no sensitive files on disk. Credentials arrive as environment variables injected by Jenkins. Claude Code cloud sessions don't get these settings; see [Cloud Session Constraints](#cloud-session-constraints).

Safety rules are the single source of truth in `shared/safety-rules.yaml`. Run `shared/generate-safety-rules.sh` to regenerate the deny list in `agent-settings.json` and the pattern blocks in `pre-bash-guard.sh`. Use `make check-safety` to verify committed output matches the generator.

To test the pre-bash-guard hook locally:
```bash
# Should block (exit 2; Claude Code ignores any other non-zero code):
echo '{"tool_input": {"command": "git push --force origin main"}}' | shared/pre-bash-guard.sh

# Should allow (exit 0):
echo '{"tool_input": {"command": "git push origin main"}}' | shared/pre-bash-guard.sh
```

---

## Cloud Session Constraints

The Librarian, and the planning agent when `planning_mode: claude` is set in `shared/config.yaml`, run as Claude Code cloud sessions (scheduled tasks / routines) rather than Jenkins jobs. Cloud sessions differ from Jenkins in three ways:

- **`gh issue`, `gh pr` and GraphQL calls are blocked.** Use `gh api` REST calls instead. Scripts that need GraphQL, such as `shared/gh-verify-trusted-edit.sh` (and so most `shared/gh-checklist.sh` actions), only work from Jenkins jobs.
- **Branches default to a `claude/` prefix.** Prompts must explicitly tell Claude to use a different branch name, e.g. `task/<epic-key>` or `librarian/<date>`.
- **Only single-repo sessions load the repo's `CLAUDE.md` and `.claude/settings.json` (including hooks).** Multi-repo sessions load neither, so prefer single-repo sessions. `shared/agent-settings.json` and `shared/pre-bash-guard.sh` are not deployed in either case, so state the safety rules inline in the prompt, as `minordomo-plan/system-prompt-cloud.md` does.

---

## Agent Startup Sequence

Planning and worker containers source `shared/bootstrap.sh <planning|worker>` before invoking Claude, which runs these scripts in order:

1. `shared/setup-env.sh` — derives `GH_TOKEN`, `JENKINS_USERNAME`, `BASE_BRANCH` from Jenkins-injected credentials
2. `shared/setup-claude.sh` — copies `agent-settings.json` to `~/.claude/settings.json` and installs the hooks in `~/.claude/hooks/`
3. `shared/setup-workspace.sh <mode>` — clones the target repo and checks out the feature branch (worker) or a task branch (planning agent)

Majordomo sources only the first two, directly from `majordomo/Jenkinsfile`. Cloud sessions use none of them.

---

## Pipeline Helper Functions

`shared/pipeline-helpers.sh` provides shared utilities for agent system prompts. Source it early in a run:

```bash
source shared/pipeline-helpers.sh
```

Available functions:
- **`has_needs_input <repo> <issue_number>`** — returns exit 0 if the GH issue carries the `needs-input` label, exit 1 otherwise
- **`extract_priority <labels_json>`** — extracts the first P0–P4 label from a GH labels JSON array, defaulting to `P2`
- **`beads_task_id_by_title <title>`** — legacy migration helper; finds a beads task ID by exact title (still present during beads→GH transition)

`shared/apply-needs-input.sh` encapsulates the needs-input protocol (apply label, post comment, optionally reset beads task, release the `stage-in-progress` claim, send a Discord message). Usage:

```bash
shared/apply-needs-input.sh "<repo>" "<issue_number>" "<beads_task_id_or_empty>" "<comment_body>"
```

Pass "" for `beads_task_id` when the epic is GH-tracked (beads reset is skipped). Exits non-zero and logs to stderr identifying the failed step if the label, comment or beads reset fails; releasing the claim and the Discord message are best-effort.

`shared/planner-error-exit.sh` encapsulates the two-step error exit for the Jenkins planning agent (apply `needs-input` and post GH comment + optionally reset beads task to open). Usage:

```bash
shared/planner-error-exit.sh "<beads_task_id_or_empty>" "<repo>" "<gh_issue_number>" "<comment_body>"
```

Pass "" for `beads_task_id` when the epic is GH-tracked. The label and comment are best-effort (failure is logged and execution continues); beads reset (when given) is required (failure causes non-zero exit).

`shared/worker-error-exit.sh` is the worker's equivalent: it applies `needs-input`, posts a GH comment and releases the stage claim, all best-effort. Usage:

```bash
shared/worker-error-exit.sh "<repo>" "<issue_number>" "<comment_body>"
```

---

## Task Identity & Ordering

**Epics:** Each epic is a GitHub Issue, and its state is held in the issue's labels (see [`docs/WORKFLOWS.md`](docs/WORKFLOWS.md)). There are no separate planning or implementation tasks.

**Epic key:** `<repo>-<slug>-<issue-number>`, e.g. `minordomo-replace_beads-436`. Branches and spec paths are named after it, so it must not change during an epic's life. Always get it from `shared/resolve-epic-key.sh` (or `gh-list-epics.sh`, which calls it); never derive it from the issue title. Epics migrated from beads keep their Story bead ID as the key, recorded in an `epic-key:<key>` label.

**Stages:** Each stage is a `Stage N: <title>` item in the `## Implementation Stages` checklist in the issue body. `shared/create-stage-checklist.py` creates the checklist from the spec doc's `## Stage N: <title>` headings, which must be numbered 1..N in order; never write it by hand.

**Trusted edits:** Most `gh-checklist.sh` actions first check that the issue body was last edited by a user in `allowed_gh_users`. If not, the issue gets the `state:blocked-untrusted-edit` label and the pipeline leaves it alone until an allowed user reviews the edit and removes the label.

**Legacy beads:** Epics that were still in beads are moved to GitHub by `shared/migrate-beads-epics.py`, which runs before Majordomo. The remaining beads scripts and `bd` calls are kept only for that transition; don't build on them.

**Stage ordering within an Epic:** determined by the checklist order in the GH issue body — stages are ticked from top to bottom. `gh-checklist.sh first-unchecked` returns the next stage number.

---

## Jenkins Job Trigger URLs

Majordomo triggers sub-agents via `shared/jenkins-trigger.sh <job-name> <epic-key> [<stage-num>]`. The script reads `JENKINS_USERNAME`, `JENKINS_API_KEY`, `ROOT_DOMAIN`, and `BASE_BRANCH` from the environment and POSTs to the Jenkins `buildWithParameters` endpoint:

```bash
# Planning agent
shared/jenkins-trigger.sh minordomo-plan "<epic_key>"

# Worker (multi-step; runs all stages in one Jenkins run)
shared/jenkins-trigger.sh minordomo-steps "<epic_key>" "<start_stage_num>"
```

Run the manual single-stage job, `minordomo-step`, from the Jenkins UI, setting `EPIC_KEY` and `STAGE_NUM`. `jenkins-trigger.sh` sends the stage as `START_STAGE_NUM`, which that job does not read.

---

## Jenkinsfile sh Step CWD Behavior

Each `sh` step in a Jenkinsfile resets the working directory to the **workspace root** — a `cd` inside one `sh` block does not carry over to subsequent `sh` calls. This matters when calling scripts with relative paths.

Example: in `shared/agent-pipeline.Jenkinsfile`, `setup-workspace.sh` does a `cd "${REPO}"` inside a `sh` block. A later, separate `sh` step runs from the workspace root again, not from `${REPO}`. So paths like `../shared/notify-pr-discord.js` (which would be correct relative to the repo subdir) must instead be `shared/notify-pr-discord.js` (relative to workspace root) in separate `sh` steps.

When adding `sh` steps that call scripts with relative paths, verify which CWD they run from. If in doubt, use an absolute path or the `dir()` step.

---

## Hard Rules for All Agents

- **Never merge PRs directly.** The pipeline opens PRs; humans merge them.
- **Never force-push.** The deny list blocks this; do not attempt workarounds.
- **One PR per epic.** Each stage is one commit on the feature branch, and the feature branch has a single PR to the base branch. The Jenkins job (`shared/publish-stage.sh`), not the worker, folds the stage into one commit, pushes it, opens the draft PR after the first stage, and ticks the stage's checklist item. Majordomo Step 9 removes the planning docs and marks the PR ready once all stages are done. Work from a failed stage is saved to a `partial/<epic-key>-<stage>-<sha>` branch.
- Spec docs land on feature branches only via merged PRs from planning agent task branches.
- **Keep `shared/check-work-needed.py` in sync with Majordomo's steps.** It runs before Majordomo and skips launching Claude when no step has anything to do. A new or changed step that isn't reflected there may never run.
- **Put deterministic commands in shared scripts, not inline in `system-prompt.md`.** Any shell command that fetches data, checks state, or calls an API belongs in a file under `shared/` and is invoked by name from the prompt. Inline shell is only acceptable for truly one-off, single-step logic that cannot be extracted. This keeps system prompts readable and commands testable.
- **New GH calls must use `gh api` REST endpoints**, not `gh issue`, `gh pr`, or GraphQL — those are blocked in Claude cloud sessions. Existing scripts that already use `gh issue`/`gh pr` are not being migrated until a dedicated epic; only net-new GH operations use `gh api`.
- **Workers never close their own stage or push.** Workers commit locally and leave the job running; `shared/publish-stage.sh` pushes the commit, ticks the checklist, and transitions labels. `shared/pre-bash-guard.sh` checks for `bd close` when `AGENT_ROLE` is `worker` or `planning`, and for `git push` when it is `worker`.

---

## Testing

```bash
make test
```

Runs shellcheck, a prompt validation script, a dry run of the setup scripts, `make check-safety`, and bats unit tests (`test/bats/`). Run before committing changes to shell scripts or system prompts.


<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:7510c1e2 -->
## Beads Issue Tracker

This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.

### Quick Reference

```bash
bd ready              # Find available work
bd show <id>          # View issue details
bd update <id> --claim  # Claim work
bd close <id>         # Complete work
```

### Rules

- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists
- Run `bd prime` for detailed command reference and session close protocol
- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files

### Beads `bd list` Status Behavior

`bd list --json` without a `--status` flag returns only **open** tasks. Tasks in `in_progress` status (claimed tasks) are excluded from the default listing. To find in-progress tasks, use `bd list --status=in_progress --json`. When looking up a task by title (e.g., to close or update it) that may have been claimed, search across all statuses:

```bash
# Search open only (default):
bd list --json | ...

# Search including in_progress:
{ bd list --json; bd list --status=in_progress --json; } | python3 -c "import sys, json; print(json.dumps([t for batch in [json.loads(l) for l in sys.stdin if l.strip()] for t in batch]))" | ...
```

**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote. See https://github.com/gastownhall/beads/blob/main/docs/SYNC_CONCEPTS.md for details and anti-patterns.

## Session Completion

**When ending a work session**, you MUST complete ALL steps below. Work is NOT complete until `git push` succeeds.

**MANDATORY WORKFLOW:**

1. **File issues for remaining work** - Create issues for anything that needs follow-up
2. **Run quality gates** (if code changed) - Tests, linters, builds
3. **Update issue status** - Close finished work, update in-progress items
4. **PUSH TO REMOTE** - This is MANDATORY:
   ```bash
   git pull --rebase
   git push
   git status  # MUST show "up to date with origin"
   ```
5. **Clean up** - Clear stashes, prune remote branches
6. **Verify** - All changes committed AND pushed
7. **Hand off** - Provide context for next session

**CRITICAL RULES:**
- Work is NOT complete until `git push` succeeds
- NEVER stop before pushing - that leaves work stranded locally
- NEVER say "ready to push when you are" - YOU must push
- If push fails, resolve and retry until it succeeds
<!-- END BEADS INTEGRATION -->
