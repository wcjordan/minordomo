# Getting Around

Reference for the repo structure and stage overview. For branching model, spec documents, and task prioritization, see [`WORKFLOWS.md`](WORKFLOWS.md).

---

## Repository Structure

```
minordomo/
├── majordomo/
│   ├── Jenkinsfile         — Majordomo main job (disableConcurrentBuilds, every 30 min, 60 min timeout)
│   └── finalize-prompt.md  — Prompt for the epic finalizer (run by run-finalizer.py)
├── minordomo-plan/
│   └── system-prompt-cloud.md — Planning agent instructions (cloud session); fetched from main by each routine
├── minordomo-step/
│   ├── Jenkinsfile         — Worker agent job (parameterized: EPIC_KEY, STAGE_NUM); manual single-step runs, interactive by default
│   ├── system-prompt.md    — Jenkins worker agent instructions
│   └── system-prompt-cloud.md — Cloud worker agent instructions; fetched from main by each worker routine
├── minordomo-steps/
│   └── Jenkinsfile         — Multi-step worker job (parameterized: EPIC_KEY, START_STAGE_NUM); runs an epic's remaining stages in one run
├── minordomo-librarian/
│   └── system-prompt.md    — Librarian agent instructions (runs as a weekly Claude Code scheduled task)
├── minordomo-sweep/
│   └── Jenkinsfile         — Sweep job: releases stale claims and files failure issues (cron: every 4 hours on main, 15 min timeout)
├── minordomo-container-builder/
│   ├── Dockerfile          — Container image for all agent jobs
│   ├── Jenkinsfile         — Builds and pushes the image to GAR (weekly cron)
│   └── requirements.txt    — Python deps bundled into the image
├── shared/
│   ├── config.yaml         — Central config: planning mode, allowed users, projects, schedule, usage limits
│   │
│   │   # Agent setup and safety
│   ├── bootstrap.sh        — Runs the three setup scripts below for worker containers
│   ├── setup-env.sh        — Derives runtime env vars from Jenkins credentials
│   ├── setup-claude.sh     — Deploys agent settings and hooks
│   ├── setup-workspace.sh  — Clones repo, checks out feature/task branches
│   ├── resume-workspace.sh — Restores the worker environment, with a fresh GitHub token, in later Jenkins steps
│   ├── agent-settings.json — Claude permissions allowlist/denylist deployed into agent containers
│   ├── .claude.json.example — Deployed as `~/.claude.json` in agent containers
│   ├── pre-bash-guard.sh   — Secondary Bash safety hook (referenced by agent-settings.json)
│   ├── safety-rules.yaml   — Source of truth for the safety rules
│   ├── generate-safety-rules.sh — Regenerates agent-settings.json's deny list and pre-bash-guard.sh from safety-rules.yaml
│   │
│   │   # Launching and running agents
│   ├── agent-pipeline.Jenkinsfile — Pipeline for minordomo-step (worker agent job)
│   ├── jenkins-trigger.sh  — Triggers a Jenkins job for an epic
│   ├── claude-trigger.sh   — Starts a cloud planning session through a repo's routine
│   ├── run-claude.sh       — Runs Claude interactively in a PTY, for minordomo-step
│   ├── stream-transcript.py — Prints an interactive session's transcript to the build log
│   ├── claude-stop-hook.js — Ends an interactive session; applies `needs-input` if Claude asked a question
│   │
│   │   # Majordomo pre-run checks
│   ├── check-schedule.py   — Skips the run outside the configured schedule
│   ├── check-usage.py      — Skips the run when weekly Claude usage is at the configured limit
│   ├── requeue-planning.sh — Requeues issues whose planning session ended without a plan PR
│   ├── majordomo.py        — Majordomo orchestration script (ingestion, planning, finalization)
│   ├── run-finalizer.py    — Runs Claude to write PR title/body, clean up planning docs, mark PR ready
│   │
│   │   # GitHub issue state
│   ├── list-new-issues.sh  — Lists a repo's issues that have not been ingested
│   ├── ensure-gh-labels.sh — Creates any missing pipeline labels on a repo
│   ├── gh-list-epics.sh    — Lists a repo's epics by pipeline label (open ones by default; optional state argument); used by majordomo.py
│   ├── gh-list-impl-ready.sh — Lists epics ready for a worker across all repos, best first
│   ├── gh-state-label.sh   — Adds, removes, or checks pipeline state labels on GH issues
│   ├── gh-claim-stage.sh   — Claims, releases, or checks an epic's `stage-in-progress` label
│   ├── gh-checklist.sh     — Manages the Implementation Stages checklist in a GH issue body
│   ├── create-stage-checklist.py — Validates a spec doc's stages and creates the checklist from them
│   ├── gh-verify-trusted-edit.sh — Pauses an epic if an untrusted user last edited the issue body
│   ├── resolve-epic-key.sh — Prints an issue's epic key; reuses an existing key if there is one
│   ├── gh-epic-key.sh      — Derives a new epic key from an issue title
│   ├── advance-finished-epics.sh — Moves epics with every stage done to final review if a worker job did not; called by majordomo.py
│   ├── git_helpers.py      — Shared git/subprocess helpers (clone, identity, script lookup) for Python scripts
│   ├── worker_session.py   — Cloud worker session records: build, parse, find current; CLI: owns-claim
│   ├── launch-cloud-worker.py — Launches a cloud worker session: merges base branch (stage 1), posts record, triggers, edits link
│   ├── sweep-stale-tasks.sh — Releases stale stage claims; called by run-sweep.sh
│   ├── run-sweep.sh        — Sweep entry point: runs sweep-stale-tasks.sh then file-failure-issues.py; dry-run on non-base branches
│   ├── jenkins-get.sh      — GETs a path from Jenkins with auth; exits with HTTP status on non-200
│   ├── failed-runs.py      — Reads failed Jenkins builds and classifies them into problems
│   ├── failure_report.py   — Pure-function module: redaction, issue title/body/runs-comment generation for pipeline-failure issues
│   ├── file-failure-issues.py — Files and updates GitHub issues for recurring pipeline failures; run by the sweep job
│   ├── update-heartbeat.sh — Writes the current UTC time to the pipeline-heartbeat issue; called by run-sweep.sh on the base branch
│   ├── check-heartbeat.sh  — Checks the pipeline-heartbeat issue; alerts the owner if over 10 hours old; run by GH Actions
│   │
│   │   # Branches and PRs
│   ├── plan-pr-state.sh    — Reports the state of an epic's plan PR
│   ├── ensure-feature-branch.sh — Creates feature/<epic_key> from the base branch if it doesn't exist yet
│   ├── delete-epic-branches.sh — Deletes feature/<epic_key> and all claude/<epic_key>-* branches when an epic closes
│   ├── complete-stage.sh   — GitHub bookkeeping after a stage's commit is on the branch: PR, tick, label transition
│   ├── publish-stage.sh    — Publishes a finished stage: one commit, the epic PR, checklist tick
│   ├── publish-cloud-stages.py — Publishes finished stages from a cloud worker's work branch to the feature branch
│   ├── push-partial-work.sh — Saves a failed stage's work to a `partial/` branch
│   ├── ensure-epic-pr.sh   — Opens the epic's draft PR if there isn't one
│   ├── epic-pr-state.sh    — Reports the state of an epic's feature→main PR
│   ├── remove-planning-docs.sh — Deletes the spec and research docs from the feature branch
│   ├── finalize-epic-pr.sh — Writes the epic PR's final title and description and marks it ready
│   ├── check-epic-pr-merged.sh — Checks for a merged epic PR (currently unused; see epic-pr-state.sh)
│   ├── check-stage-pushed.sh — Checks whether a stage's commit is on the feature branch; used by the sweep
│   │
│   │   # Error handling, reporting and notifications
│   ├── pipeline-helpers.sh — Shell functions for agent prompts
│   ├── apply-needs-input.sh — Pauses an epic with a question for a human
│   ├── worker-error-exit.sh — Worker error exit: label, comment, release the claim
│   ├── handle-worker-exit.py — Handles a failed claude exit: saves partial work, posts a comment, conditionally releases the claim
│   ├── write-job-error.sh  — Appends a structured run-log error for setup and job-level failures
│   ├── write-worker-exit-error.sh — Appends a structured run-log error when claude exits non-zero
│   ├── collect-stage-reports.sh — Joins job-error and per-stage reports; fires Discord notifications
│   ├── check-run-errors.py — Fails the build if an agent's run log reports errors
│   ├── report-token-usage.py — Summarizes token usage and cost in the build log
│   ├── notify-failure.py   — Sends SES failure email; always exits 0 (notification failure must not break builds)
│   ├── notify-pr-discord.js — Sends a Discord message for each PR the run log reports as ready for review; always exits 0
│   ├── discord-send.js     — Sends a single Discord message
│   │
├── test/
│   ├── bats/               — Bats unit tests for shared shell scripts
│   ├── fixtures/           — Test fixture data
│   ├── run-all.sh          — Test runner (invoked by `make test`)
│   ├── run-bats.sh         — Runs the bats files in parallel, one per CPU (override with `BATS_JOBS`)
│   ├── bats-version.sh     — Sets the bats version that `make test` uses, and where it is installed
│   ├── install-deps.sh     — Installs shellcheck/jq via brew or apt-get when missing, and the fixed bats version from GitHub
│   ├── dry-run.sh          — Smoke test of the setup scripts, without external accounts
│   ├── shellcheck.sh       — Shellcheck linter
│   └── validate-prompts.py — System prompt validation script
├── vars/
│   └── notifyFailure.groovy — Jenkins shared library step; sends the failure email via notify-failure.py
├── docs/
│   ├── GETTING_AROUND.md   — This file
│   ├── WORKFLOWS.md        — Branching model, spec docs, prioritization
│   ├── agent-workflow-spec.md — System capabilities and Majordomo run sequence
│   ├── FUTURE_WORK.md      — Planned capabilities not yet implemented
│   ├── plan/               — Design docs, e.g. for the interactive step agent
│   ├── planning/           — Spec docs, on feature branches only
│   ├── research/           — Planning research notes, on feature branches only
│   ├── suggestions/        — Doc suggestions from agents; the Librarian integrates and deletes them
│   └── setup/
│       ├── aws-ses-setup.md — AWS SES setup guide (IAM policy, email verification, Jenkins credentials)
│       ├── claude-cloud-planner-setup.md — Cloud planning agent setup guide (routines, Jenkins credentials)
│       ├── claude-cloud-worker-setup.md — Cloud worker setup guide (routine, credentials, ruleset, switch over)
│       ├── cloud-session-tests.md — Running `make test` in a Claude Code cloud session
│       ├── discord-webhook-setup.md — Discord webhook setup guide (Jenkins credential, channel config)
│       └── librarian-scheduled-task-setup.md — Librarian Claude Code scheduled task setup guide
├── .github/workflows/ci.yml — Runs `make test` on pull requests that are ready for review (not drafts, or PRs that only change `docs/planning/` or `docs/research/`)
├── .github/workflows/pipeline-heartbeat.yml — Checks the pipeline heartbeat every 6 hours; alerts if stale
├── AGENTS.md                — Symlink to CLAUDE.md
├── CLAUDE.md                — Agent trust model and implementation patterns
├── README.md                — Setup and configuration
└── Makefile                 — `make test`, `make check-safety`
```

---

## System Capabilities

The pipeline is fully operational. Key capabilities:

| Capability | Description |
|---|---|
| GH Issue ingestion | Polls GH Issues → labels new ones for planning |
| Planning agent loop | Research, Q&A, spec doc, plan approval spinoff |
| Task prioritization | Continuity, then priority label, then issue number |
| Worker agents | Implement and commit each stage; Jenkins workers run via `minordomo-steps` (all stages in one run); cloud workers run as Claude Code sessions and push to a work branch; Majordomo publishes cloud stages to the feature branch |
| Feature→main PRs | One per epic; opened as a draft after the first stage, then cleaned up and marked ready when all stages are done |
| GH issue state tracking | Pipeline state labels and checklist in GH issue body; `gh-list-epics.sh` for state queries |
| Planning priority guard | Defers planning if higher-priority implementation work is available |
| Idle skip | `shared/majordomo.py` checks state inline at each step and skips steps with nothing to do; exits 0 without launching anything when there is no work |
| Failure notifications | SES email on pipeline failure; triggered by hard Jenkins failure or agent-reported errors |
| Discord PR notifications | Discord message when Majordomo marks an epic's PR ready for review, or when an agent in a Jenkins job needs input; `discord-webhook-url` Jenkins credential required |
| Cloud planning agent | Majordomo starts a Claude Code cloud session for each planning run; each repo has its own routine |
| Stale task sweep | Every 4 hours (main only): releases stale stage claims, files GitHub issues for recurring pipeline failures, and updates the pipeline heartbeat |
| Pipeline heartbeat | Sweep writes a timestamp to a GH issue each run; a GH Actions workflow (`pipeline-heartbeat.yml`) alerts the owner if the timestamp is over 10 hours old |
| Documentation Librarian | Weekly Claude Code scheduled task: detects structural and content drift in docs, integrates agent suggestions from `docs/suggestions/`, opens a PR to main when changes are needed |

See [`docs/agent-workflow-spec.md`](agent-workflow-spec.md) for the full capability descriptions and Majordomo run sequence. See [`docs/FUTURE_WORK.md`](FUTURE_WORK.md) for planned capabilities not yet implemented.
