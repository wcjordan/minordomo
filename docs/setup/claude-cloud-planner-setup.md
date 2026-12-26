# Claude Code Cloud Planner Setup

This guide covers the manual steps required before switching `planning_mode: claude` in production. The cloud planner runs `minordomo-plan/system-prompt-cloud.md` as a Claude Code scheduled task (routine) instead of a Jenkins job.

---

## Prerequisites

- Claude Code account with scheduled tasks enabled
- GitHub connected to your Claude Code account
- `gh` CLI authenticated (`gh auth status` should succeed)
- Jenkins instance with credentials management access

---

## Overview

Majordomo triggers one routine per target repo. Each routine:
- Uses the same saved prompt: `minordomo-plan/system-prompt-cloud.md`
- Receives task parameters via fire payload
- Runs against a single target repo (which auto-loads its `CLAUDE.md` and `.claude/settings.json`)

The five repos currently tracked by Majordomo are: `minordomo`, `chalk`, `gcp-setup`, `forester`, `number-quest`.

---

## Step 1: Create One Routine Per Target Repo

Repeat the following steps for each of the five repos.

1. Go to `https://claude.ai/code/routines` and click **New scheduled task**.
2. **Name:** `minordomo-planner-<repo>` (e.g. `minordomo-planner-chalk`).
3. **Prompt:** Paste the full contents of `minordomo-plan/system-prompt-cloud.md`.
4. **Trigger:** Select **API only** (no schedule, no GitHub event trigger).
5. **Repository:** Select `wcjordan/<repo>` (e.g. `wcjordan/chalk`).
6. **Environment:** Use the default environment. Add `GH_TOKEN` if it is not auto-provided by the GitHub connection.
7. Click **Create**.
8. In the **API token** dialog that appears immediately after creation, copy:
   - The **fire URL** (e.g. `https://api.anthropic.com/v1/claude_code/routines/trig_01.../fire`)
   - The **bearer token** (e.g. `sk-ant-oat01-...`)

   > **Important:** The token is shown only once. Store it immediately.

---

## Step 2: Store Credentials in Jenkins

For each repo, add two Jenkins credentials of type **Secret text**:

| Credential ID | Value |
|---|---|
| `CLAUDE_ROUTINE_FIRE_URL_<UPPER_REPO>` | The fire URL copied in Step 1 |
| `CLAUDE_ROUTINE_TOKEN_<UPPER_REPO>` | The bearer token copied in Step 1 |

The `<UPPER_REPO>` suffix is the repo name uppercased with hyphens replaced by underscores:

| Repo | Credential suffix |
|---|---|
| `minordomo` | `MINORDOMO` |
| `chalk` | `CHALK` |
| `gcp-setup` | `GCP_SETUP` |
| `forester` | `FORESTER` |
| `number-quest` | `NUMBER_QUEST` |

**Examples:**
- `CLAUDE_ROUTINE_FIRE_URL_CHALK`
- `CLAUDE_ROUTINE_TOKEN_CHALK`
- `CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP`
- `CLAUDE_ROUTINE_TOKEN_GCP_SETUP`

This naming convention matches what `shared/claude-trigger.sh` looks up at runtime.

---

## Step 3: Update the Majordomo Jenkinsfile

Add the new credentials to the `environment` block in `majordomo/Jenkinsfile`. Add one pair per repo inside the existing `environment { ... }` block:

```groovy
environment {
    // ... existing credentials ...
    CLAUDE_ROUTINE_FIRE_URL_MINORDOMO  = credentials('CLAUDE_ROUTINE_FIRE_URL_MINORDOMO')
    CLAUDE_ROUTINE_TOKEN_MINORDOMO     = credentials('CLAUDE_ROUTINE_TOKEN_MINORDOMO')
    CLAUDE_ROUTINE_FIRE_URL_CHALK      = credentials('CLAUDE_ROUTINE_FIRE_URL_CHALK')
    CLAUDE_ROUTINE_TOKEN_CHALK         = credentials('CLAUDE_ROUTINE_TOKEN_CHALK')
    CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP  = credentials('CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP')
    CLAUDE_ROUTINE_TOKEN_GCP_SETUP     = credentials('CLAUDE_ROUTINE_TOKEN_GCP_SETUP')
    CLAUDE_ROUTINE_FIRE_URL_FORESTER   = credentials('CLAUDE_ROUTINE_FIRE_URL_FORESTER')
    CLAUDE_ROUTINE_TOKEN_FORESTER      = credentials('CLAUDE_ROUTINE_TOKEN_FORESTER')
    CLAUDE_ROUTINE_FIRE_URL_NUMBER_QUEST = credentials('CLAUDE_ROUTINE_FIRE_URL_NUMBER_QUEST')
    CLAUDE_ROUTINE_TOKEN_NUMBER_QUEST  = credentials('CLAUDE_ROUTINE_TOKEN_NUMBER_QUEST')
}
```

Add these lines to the `Majordomo` stage's `environment` block (not the `Beads Status` stage).

---

## Step 4: Verify Branch Protection

The plan PR is opened from `task/<beads_task_id>` to `feature/<epic_key>`. Verify the following in each target repo on GitHub:

- `task/*` branches are **not** protected (they are created by the cloud session and must be pushable without review).
- If `feature/*` branches require review before merge, confirm the connected GitHub user (`wcjordan`) can open and satisfy the review requirement (e.g. they are a repo admin or approver).

To check in each repo:
1. Go to `Settings → Branches` on GitHub.
2. Confirm no branch protection rule matches `task/*`.
3. If a rule matches `feature/*`, note the required reviewers and confirm `wcjordan` can approve.

---

## Step 5: Switch the Config

Once all five routines are created and credentials are stored in Jenkins, enable cloud planning:

```yaml
# shared/config.yaml
planning_mode: claude   # was: jenkins
```

Commit and push to `main`. Majordomo will use cloud sessions for all planning triggers on the next run.

To roll back to Jenkins-based planning:

```yaml
planning_mode: jenkins
```

Commit and push to `main`.

---

## Partial Rollout

`planning_mode` is a global setting — it applies to all repos or none. Per-repo overrides are not supported in V1. A future change could add a `planning_mode` field per project entry in `shared/config.yaml`'s `projects:` list.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `claude-trigger.sh` exits non-zero with `HTTP 401` | Invalid or expired bearer token | Regenerate the token in the routine UI on `claude.ai/code/routines`, update the Jenkins credential |
| `claude-trigger.sh` exits non-zero with `HTTP 503` | Routine not found or fire URL wrong | Verify the fire URL matches the routine's API token dialog; recreate the credential |
| `CLAUDE_ROUTINE_FIRE_URL_* is not set` error in Jenkins | Credential not added to Jenkinsfile environment block | Add the credential binding to `majordomo/Jenkinsfile` (Step 3) |
| Cloud session does not start | Routine is paused | Go to `claude.ai/code/routines`, find `minordomo-planner-<repo>`, and resume it |
| Session starts but exits without a PR or questions comment | Session crashed; check the session transcript on `claude.ai/code/routines` | Review the transcript for errors; the sweep job will reset the bead within the next sweep cycle |
| Plan bead stays `in_progress` after session posts questions | Sweep job has not run yet | The sweep job checks for `needs-input` label and resets the bead; wait for the next 30-minute Majordomo run |
