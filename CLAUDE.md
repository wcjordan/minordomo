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

The Librarian, the planning agent, and (for repos configured with `worker: claude`) the worker agent run as Claude Code cloud sessions (scheduled tasks / routines) rather than Jenkins jobs. Cloud sessions differ from Jenkins in five ways:

- **`gh issue`, `gh pr` and GraphQL calls are blocked.** Use `gh api` REST calls instead. Scripts that need GraphQL, such as `shared/gh-verify-trusted-edit.sh` (and so most `shared/gh-checklist.sh` actions), only work from Jenkins jobs.
- **Branches default to a `claude/` prefix.** Prompts must explicitly tell Claude to use a different branch name, e.g. `task/<epic-key>` or `librarian/<date>`.
- **PRs are opened as drafts by default.** Prompts that want a PR ready for review must say so explicitly and pass `--field draft=false` (not `-f` or `--raw-field`, which send the string `"false"` and are treated as truthy by the API).
- **Only single-repo sessions load the repo's `CLAUDE.md` and `.claude/settings.json` (including hooks).** Multi-repo sessions load neither, so prefer single-repo sessions. `shared/agent-settings.json` and `shared/pre-bash-guard.sh` are not deployed in either case, so state the safety rules inline in the prompt, as `minordomo-plan/system-prompt-cloud.md` does.
- **Cloud sessions act as `wcjordan`, not the bot.** Pushes and comments from a cloud session are attributed to `wcjordan`, while Jenkins jobs use `jenkins-flipperkid[bot]`. This means: session records in issue comments are only trusted when posted by the bot (sessions can't forge them); and branch rulesets that restrict `feature/*` must not include `wcjordan` or admin roles as bypass actors, or cloud sessions would bypass them too.

---

## Agent Startup Sequence

This section describes the Jenkins worker startup sequence. Cloud worker sessions use none of these scripts — they receive parameters through the fire payload and set up the workspace themselves.

**Jenkins** worker containers source `shared/bootstrap.sh` before invoking Claude, which runs these scripts in order:

1. `shared/setup-env.sh` — derives `GH_TOKEN`, `JENKINS_USERNAME`, `BASE_BRANCH` from Jenkins-injected credentials
2. `shared/setup-claude.sh` — copies `agent-settings.json` to `~/.claude/settings.json` and installs the hooks in `~/.claude/hooks/`
3. `shared/setup-workspace.sh` — clones the target repo and checks out the feature branch

Every Jenkins `sh` step is a new shell, so the worker jobs' later steps source `shared/resume-workspace.sh` to get this environment back. GitHub App tokens expire after an hour, so the worker jobs bind `github-app` again (`withGitHubToken`) for each step that needs GitHub. Never bind it once around a whole job.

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

`shared/apply-needs-input.sh` encapsulates the needs-input protocol (apply label, post comment, release the `stage-in-progress` claim, send a Discord message). Usage:

```bash
shared/apply-needs-input.sh "<repo>" "<issue_number>" "<comment_body>"
```

Exits non-zero and logs to stderr identifying the failed step if the label or comment fails; releasing the claim and the Discord message are best-effort.

`shared/worker-error-exit.sh` is the worker's equivalent: it applies `needs-input`, posts a GH comment and releases the stage claim, all best-effort. Usage:

```bash
shared/worker-error-exit.sh "<repo>" "<issue_number>" "<comment_body>"
```

---

## Task Identity & Ordering

**Epics:** Each epic is a GitHub Issue, and its state is held in the issue's labels (see [`docs/WORKFLOWS.md`](docs/WORKFLOWS.md)). There are no separate planning or implementation tasks.

**Epic key:** `<repo>-<slug>-<issue-number>`, e.g. `minordomo-add_feature-99`. Branches and spec paths are named after it, so it must not change during an epic's life. Always get it from `shared/resolve-epic-key.sh` (or `gh-list-epics.sh`, which calls it); never derive it from the issue title. An epic whose key was not derived from its title keeps its original key, recorded in an `epic-key:<key>` label.

**Stages:** Each stage is a `Stage N: <title>` item in the `## Implementation Stages` checklist in the issue body. `shared/create-stage-checklist.py` creates the checklist from the spec doc's `## Stage N: <title>` headings, which must be numbered 1..N in order; never write it by hand.

**Trusted edits:** Most `gh-checklist.sh` actions first check that the issue body was last edited by a user in `allowed_gh_users`. If not, the issue gets the `state:blocked-untrusted-edit` label and the pipeline leaves it alone until an allowed user reviews the edit and removes the label.

**Stage ordering within an Epic:** determined by the checklist order in the GH issue body — stages are ticked from top to bottom. `gh-checklist.sh first-unchecked` returns the next stage number.

---

## Jenkins Job Trigger URLs

Majordomo triggers sub-agents via `shared/jenkins-trigger.sh <job-name> <epic-key> [<stage-num>]`. The script reads `JENKINS_USERNAME`, `JENKINS_API_KEY`, `ROOT_DOMAIN`, and `BASE_BRANCH` from the environment and POSTs to the Jenkins `buildWithParameters` endpoint:

```bash
# Worker (multi-step; runs all stages in one Jenkins run)
shared/jenkins-trigger.sh minordomo-steps "<epic_key>" "<start_stage_num>"
```

The single-stage job, `minordomo-step`, is only run manually, from the Jenkins UI or with `shared/jenkins-trigger.sh minordomo-step "<epic_key>" "<stage_num>"`. Its stage parameter is `STAGE_NUM` rather than `START_STAGE_NUM`; the script sends the right one for each job.

Jenkins learns a job's parameters from the last run of its Jenkinsfile and silently drops any it doesn't know. After a merge that adds or renames parameters, the first run of the job gets none of the new ones and fails; it does register them, so trigger the job again.

---

## Jenkinsfile sh Step CWD Behavior

Each `sh` step in a Jenkinsfile resets the working directory to the **workspace root** — a `cd` inside one `sh` block does not carry over to subsequent `sh` calls. This matters when calling scripts with relative paths.

Example: in `shared/agent-pipeline.Jenkinsfile`, `setup-workspace.sh` does a `cd "${REPO}"` inside a `sh` block. A later, separate `sh` step runs from the workspace root again, not from `${REPO}`. So paths like `../shared/notify-pr-discord.js` (which would be correct relative to the repo subdir) must instead be `shared/notify-pr-discord.js` (relative to workspace root) in separate `sh` steps.

When adding `sh` steps that call scripts with relative paths, verify which CWD they run from. If in doubt, use an absolute path or the `dir()` step.

A Jenkinsfile must save the run log to `currentBuild.description` before anything can fail the job. The sweep (`shared/file-failure-issues.py`) and the failure email both read the build description to classify failures; if the job fails before setting it, the failure is filed under `unknown/failed` with no diagnosis.

---

## Hard Rules for All Agents

- **Never merge PRs directly.** The pipeline opens PRs; humans merge them.
- **Never force-push.** The deny list blocks this; do not attempt workarounds.
- **One PR per epic.** Each stage is one commit on the feature branch, and the feature branch has a single PR to the base branch. The Jenkins job (`shared/publish-stage.sh`), not the worker, folds the stage into one commit, pushes it, opens the draft PR after the first stage, and ticks the stage's checklist item. Majordomo (`shared/majordomo.py` via `shared/run-finalizer.py`) removes the planning docs and marks the PR ready once all stages are done. Work from a failed stage is saved to a `partial/<epic-key>-<stage>-<sha>` branch.
- Spec docs land on feature branches only via merged PRs from planning agent task branches.
- **Put deterministic commands in shared scripts, not inline in agent prompts.** Any shell command that fetches data, checks state, or calls an API belongs in a file under `shared/` and is invoked by name from the prompt. Inline shell is only acceptable for truly one-off, single-step logic that cannot be extracted. This keeps prompts readable and commands testable.
- **New GH calls must use `gh api` REST endpoints**, not `gh issue`, `gh pr`, or GraphQL — those are blocked in Claude cloud sessions. Existing scripts that already use `gh issue`/`gh pr` are not being migrated until a dedicated epic; only net-new GH operations use `gh api`.
- **Jenkins workers never push.** Jenkins workers commit locally and leave the job running; `shared/publish-stage.sh` pushes the commit, ticks the checklist, and transitions labels. `shared/pre-bash-guard.sh` blocks `git push` when `AGENT_ROLE` is `worker`. Cloud workers push to their own `claude/<epic_key>-*` work branch only; Majordomo publishes those commits to the feature branch.

---

## Dry Runs

**Majordomo dry run:** `python3 shared/majordomo.py --dry-run` reads GitHub and prints what it would do without changing any state or starting any agents. The Majordomo Jenkins job always passes `--dry-run` on branches other than the base branch.

**Finalizer dry run:** `python3 shared/run-finalizer.py --dry-run <repo> <base_branch> <epic_key> <issue_number>` runs Claude with a step limit and prints the generated PR title, body, and any doc changes without pushing anything. Use this to test `majordomo/finalize-prompt.md` changes.

**Sweep dry run:** `shared/run-sweep.sh` on any branch other than the base branch skips stale-claim release and passes `--dry-run` to `file-failure-issues.py`, printing what would be done without writing to GitHub. Run `python3 shared/file-failure-issues.py --dry-run` directly to test filing logic locally.

**Adding writes to scripts Majordomo calls:** Any script that Majordomo reads through (e.g. `gh-state-label.sh`, `ensure-gh-labels.sh`) must check `MAJORDOMO_DRY_RUN=1` and skip writes when it is set. The dry run relies on this to preview actions without side effects.

---

## Testing

```bash
make test
```

Runs shellcheck, a prompt validation script, a dry run of the setup scripts, `make check-safety`, and bats unit tests (`test/bats/`). Run before committing changes to shell scripts or system prompts.

`test/run-bats.sh` runs the bats files in parallel, one per CPU; set `BATS_JOBS` to change how many run at once. Tests within a file run in order. A test must not share a fixed port or path with a test in another file, or write to the checkout. Output from failed files is printed at the end.

CI has a newer version of bats than cloud sessions, so tests must pass with both. After changing anything in `test/`, also run `make test` with CI's version; see [`docs/setup/cloud-session-tests.md`](docs/setup/cloud-session-tests.md#bats-versions).

For running the tests in a Claude Code cloud session, see [`docs/setup/cloud-session-tests.md`](docs/setup/cloud-session-tests.md).

---

## Tracking Work

Work is tracked in GitHub issues. File an issue for any follow-up work you find, using `gh api`.
