# Getting Around

Reference for the repo structure and stage overview. For branching model, spec documents, and task prioritization, see [`WORKFLOWS.md`](WORKFLOWS.md).

---

## Repository Structure

```
minordomo/
├── majordomo/
│   ├── Jenkinsfile         — Majordomo main job (disableConcurrentBuilds, every 30 min, 60 min timeout)
│   └── system-prompt.md    — Majordomo agent instructions (Steps 1–10)
├── minordomo-plan/
│   ├── Jenkinsfile         — Planning agent job (parameterized: EPIC_KEY); used when planning_mode is jenkins
│   ├── system-prompt.md    — Planning agent instructions (Jenkins)
│   └── system-prompt-cloud.md — Planning agent instructions (cloud session); fetched from main by each routine
├── minordomo-step/
│   ├── Jenkinsfile         — Worker agent job (parameterized: EPIC_KEY, STAGE_NUM); manual single-step runs, interactive by default
│   └── system-prompt.md    — Worker agent instructions
├── minordomo-steps/
│   └── Jenkinsfile         — Multi-step worker job (parameterized: EPIC_KEY, START_STAGE_NUM); runs an epic's remaining stages in one run
├── minordomo-librarian/
│   └── system-prompt.md    — Librarian agent instructions (runs as a weekly Claude Code scheduled task)
├── minordomo-sweep/
│   └── Jenkinsfile         — Stale task sweep job (cron: every 4 hours, 15 min timeout)
├── minordomo-container-builder/
│   ├── Dockerfile          — Container image for all agent jobs
│   ├── Jenkinsfile         — Builds and pushes the image to GAR (weekly cron)
│   └── requirements.txt    — Python deps bundled into the image
├── shared/
│   ├── config.yaml         — Central config: planning mode, allowed users, projects, schedule, usage limits
│   │
│   │   # Agent setup and safety
│   ├── bootstrap.sh        — Runs the three setup scripts below for planning and worker containers
│   ├── setup-env.sh        — Derives runtime env vars from Jenkins credentials
│   ├── setup-claude.sh     — Deploys agent settings and hooks
│   ├── setup-workspace.sh  — Clones repo, checks out feature/task branches
│   ├── agent-settings.json — Claude permissions allowlist/denylist deployed into agent containers
│   ├── .claude.json.example — Deployed as `~/.claude.json` in agent containers
│   ├── pre-bash-guard.sh   — Secondary Bash safety hook (referenced by agent-settings.json)
│   ├── safety-rules.yaml   — Source of truth for the safety rules
│   ├── generate-safety-rules.sh — Regenerates agent-settings.json's deny list and pre-bash-guard.sh from safety-rules.yaml
│   │
│   │   # Launching and running agents
│   ├── agent-pipeline.Jenkinsfile — Pipeline shared by minordomo-plan and minordomo-step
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
│   ├── check-work-needed.py — Skips Claude when Majordomo has nothing to do
│   │
│   │   # GitHub issue state
│   ├── list-new-issues.sh  — Lists a repo's issues that have not been ingested
│   ├── ensure-gh-labels.sh — Creates any missing pipeline labels on a repo
│   ├── gh-list-epics.sh    — Lists a repo's open epics by pipeline label; used by Majordomo and check-work-needed.py
│   ├── gh-list-impl-ready.sh — Lists epics ready for a worker across all repos, best first
│   ├── gh-state-label.sh   — Adds, removes, or checks pipeline state labels on GH issues
│   ├── gh-claim-stage.sh   — Claims, releases, or checks an epic's `stage-in-progress` label
│   ├── gh-checklist.sh     — Manages the Implementation Stages checklist in a GH issue body
│   ├── create-stage-checklist.py — Validates a spec doc's stages and creates the checklist from them
│   ├── gh-verify-trusted-edit.sh — Pauses an epic if an untrusted user last edited the issue body
│   ├── resolve-epic-key.sh — Prints an issue's epic key; reuses an existing key if there is one
│   ├── gh-epic-key.sh      — Derives a new epic key from an issue title
│   ├── sweep-stale-tasks.sh — Releases stale stage claims; run by minordomo-sweep
│   │
│   │   # Branches and PRs
│   ├── plan-pr-state.sh    — Reports the state of an epic's plan PR
│   ├── publish-stage.sh    — Publishes a finished stage: one commit, the epic PR, checklist tick
│   ├── push-partial-work.sh — Saves a failed stage's work to a `partial/` branch
│   ├── ensure-epic-pr.sh   — Opens the epic's draft PR if there isn't one
│   ├── epic-pr-state.sh    — Reports the state of an epic's feature→main PR
│   ├── remove-planning-docs.sh — Deletes the spec and research docs from the feature branch
│   ├── finalize-epic-pr.sh — Writes the epic PR's final title and description and marks it ready
│   ├── check-epic-pr-merged.sh — Checks for a merged epic PR (currently unused; see epic-pr-state.sh)
│   │
│   │   # Error handling, reporting and notifications
│   ├── pipeline-helpers.sh — Shell functions for agent prompts
│   ├── apply-needs-input.sh — Pauses an epic with a question for a human
│   ├── worker-error-exit.sh — Worker error exit: label, comment, release the claim
│   ├── planner-error-exit.sh — Jenkins planning agent error exit: label and comment
│   ├── post-gh-issue-comment.sh — Applies `needs-input` and posts a comment; used by planner-error-exit.sh
│   ├── check-run-errors.py — Fails the build if an agent's run log reports errors
│   ├── report-token-usage.py — Summarizes token usage and cost in the build log
│   ├── notify-failure.py   — Sends SES failure email; always exits 0 (notification failure must not break builds)
│   ├── notify-pr-discord.js — Sends a Discord message for each PR the run log reports as ready for review; always exits 0
│   ├── discord-send.js     — Sends a single Discord message
│   │
│   │   # Legacy beads support, kept until all epics are tracked in GitHub
│   ├── migrate-beads-epics.py — Migrates epics still in beads to GH issue tracking; run before Majordomo
│   ├── beads-write.sh      — Wraps a `bd` write with a Dolt pull and push
│   ├── get-story-key.sh    — Looks up the epic key, issue and repo of a bead
│   ├── list-story-beads.sh — Lists open Story beads; used by the migration
│   ├── check-pr-merged.sh  — Checks for a bead's merged PR; used by the sweep
│   ├── check-stage-pushed.sh — Checks whether a stage's commit is on the feature branch; used by the sweep
│   ├── create-stage-beads.py — No longer called; replaced by create-stage-checklist.py
│   ├── check-bead-titles.py — No longer called
│   ├── list-impl-tasks-ready.sh — No longer called; replaced by gh-list-impl-ready.sh
│   ├── list-plan-beads.sh  — No longer called
│   └── list-story-stage-tasks.sh — No longer called
├── test/
│   ├── bats/               — Bats unit tests for shared shell scripts
│   ├── fixtures/           — Test fixture data
│   ├── run-all.sh          — Test runner (invoked by `make test`)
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
│       ├── discord-webhook-setup.md — Discord webhook setup guide (Jenkins credential, channel config)
│       └── librarian-scheduled-task-setup.md — Librarian Claude Code scheduled task setup guide
├── .github/workflows/ci.yml — Runs `make test` on pull requests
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
| Worker agents | Implement and commit each stage; the job publishes it to the epic's single PR; multi-step runs (`minordomo-steps`) execute all stages for an epic in a single Jenkins run |
| Feature→main PRs | One per epic; opened as a draft after the first stage, then cleaned up and marked ready when all stages are done |
| GH issue state tracking | Pipeline state labels and checklist in GH issue body; `gh-list-epics.sh` for state queries |
| Planning priority guard | Defers planning if higher-priority implementation work is available |
| Idle skip | Majordomo only launches Claude when a GH issue or PR needs action |
| Failure notifications | SES email on pipeline failure; triggered by hard Jenkins failure or agent-reported errors |
| Discord PR notifications | Discord message when Majordomo marks an epic's PR ready for review, or when an agent in a Jenkins job needs input; `discord-webhook-url` Jenkins credential required |
| Cloud planning agent | Majordomo can start a Claude Code cloud session instead of a Jenkins job; controlled by `planning_mode` in `shared/config.yaml` |
| Stale task sweep | Every 4 hours, releases stage claims more than 12 hours old, left behind by Jenkins crashes |
| Documentation Librarian | Weekly Claude Code scheduled task: detects structural and content drift in docs, integrates agent suggestions from `docs/suggestions/`, opens a PR to main when changes are needed |

See [`docs/agent-workflow-spec.md`](agent-workflow-spec.md) for the full capability descriptions and Majordomo run sequence. See [`docs/FUTURE_WORK.md`](FUTURE_WORK.md) for planned capabilities not yet implemented.
