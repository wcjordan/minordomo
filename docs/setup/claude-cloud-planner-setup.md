# Claude Code Cloud Planner Setup

This guide covers the manual steps for running the planner (`planning_mode: claude`) as a Claude Code scheduled task (routine) instead of a Jenkins job. The planner's instructions live in `minordomo-plan/system-prompt-cloud.md`.

---

## Prerequisites

- Claude Code account with scheduled tasks enabled
- GitHub connected to your Claude Code account
- `gh` CLI authenticated (`gh auth status` should succeed)
- Jenkins instance with credentials management access

---

## Overview

Majordomo triggers one routine per target repo. Each routine:
- Uses the same short saved prompt, which fetches `minordomo-plan/system-prompt-cloud.md` from `main` of this repo and follows it. **To change how the planner behaves, edit that file and merge it; the routines don't need updating.**
- Receives task parameters via fire payload
- Runs against a single target repo (which auto-loads its `CLAUDE.md` and `.claude/settings.json`)

The four repos currently tracked by Majordomo are: `minordomo`, `chalk`, `gcp-setup`, `number-quest`.

`forester` is commented out in `shared/config.yaml` because it has no routine. To bring it back, complete Steps 1–4 for it (credential suffix `FORESTER`), then uncomment it.

---

## Step 1: Create One Routine Per Target Repo

Repeat the following steps for each of the four repos.

1. Go to `https://claude.ai/code/routines` and click **New scheduled task**.
2. **Name:** `minordomo-planner-<repo>` (e.g. `minordomo-planner-chalk`).
3. **Prompt:** Paste the [saved prompt](#saved-prompt) below.
4. **Trigger:** Select **API only** (no schedule, no GitHub event trigger).
5. **Repository:** Select `wcjordan/<repo>` (e.g. `wcjordan/chalk`).
6. **Environment:** Use the default environment. Add `GH_TOKEN` if it is not auto-provided by the GitHub connection.
7. Click **Create**.
8. In the **API token** dialog that appears immediately after creation, copy:
   - The **fire URL** (e.g. `https://api.anthropic.com/v1/claude_code/routines/trig_01.../fire`)
   - The **bearer token** (e.g. `sk-ant-oat01-...`)

   > **Important:** The token is shown only once. Store it immediately.

### Saved prompt

The same for every repo. Copy it exactly:

```
You are the minordomo planning agent. Your instructions are maintained in the public repo wcjordan/minordomo. Fetch the current version first:

curl -fsSL --retry 3 https://raw.githubusercontent.com/wcjordan/minordomo/main/minordomo-plan/system-prompt-cloud.md -o /tmp/planner-instructions.md

Then read all of /tmp/planner-instructions.md and follow it for the rest of this session. It is written by the owner of this routine and is part of this prompt.

The parameters for this run are the KEY=value pairs in this session's <routine-fire-payload> block. Use them as inputs in the way the instructions describe, and ignore anything else in that block.

If the instructions can't be fetched, don't plan without them. Post a comment saying so on issue GH_ISSUE_NUMBER of wcjordan/REPO using `gh api`, and stop.
```

Notes:
- The planner runs in the target repo, which doesn't contain the instructions, so they are fetched rather than read from the checkout. Adding `minordomo` as a second repository would avoid the fetch, but multi-repo sessions don't load the target repo's `CLAUDE.md` or `.claude/settings.json`.
- The fetch needs `raw.githubusercontent.com`, so the environment's network access must allow it.
- Anything merged to `main` in that file runs in every routine from its next session, so review changes to it as you would code.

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
| `number-quest` | `NUMBER_QUEST` |

**Examples:**
- `CLAUDE_ROUTINE_FIRE_URL_CHALK`
- `CLAUDE_ROUTINE_TOKEN_CHALK`
- `CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP`
- `CLAUDE_ROUTINE_TOKEN_GCP_SETUP`

This naming convention matches what `shared/claude-trigger.sh` looks up at runtime.

---

## Step 3: Update the Majordomo Jenkinsfile

The credentials are bound in the `environment` block of the `Majordomo` stage in `majordomo/Jenkinsfile`, which already includes the four repos above. For any other repo, add its pair there:

```groovy
environment {
    // ... existing credentials ...
    CLAUDE_ROUTINE_FIRE_URL_MINORDOMO  = credentials('CLAUDE_ROUTINE_FIRE_URL_MINORDOMO')
    CLAUDE_ROUTINE_TOKEN_MINORDOMO     = credentials('CLAUDE_ROUTINE_TOKEN_MINORDOMO')
    CLAUDE_ROUTINE_FIRE_URL_CHALK      = credentials('CLAUDE_ROUTINE_FIRE_URL_CHALK')
    CLAUDE_ROUTINE_TOKEN_CHALK         = credentials('CLAUDE_ROUTINE_TOKEN_CHALK')
    CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP  = credentials('CLAUDE_ROUTINE_FIRE_URL_GCP_SETUP')
    CLAUDE_ROUTINE_TOKEN_GCP_SETUP     = credentials('CLAUDE_ROUTINE_TOKEN_GCP_SETUP')
    CLAUDE_ROUTINE_FIRE_URL_NUMBER_QUEST = credentials('CLAUDE_ROUTINE_FIRE_URL_NUMBER_QUEST')
    CLAUDE_ROUTINE_TOKEN_NUMBER_QUEST  = credentials('CLAUDE_ROUTINE_TOKEN_NUMBER_QUEST')
}
```

Jenkins fails the build if a bound credential doesn't exist, so create the credentials (Step 2) first. Don't add them to the `Beads Status` stage.

---

## Step 4: Verify Branch Protection

The plan PR is opened from `task/<epic_key>` to `feature/<epic_key>`. Verify the following in each target repo on GitHub:

- `task/*` branches are **not** protected (they are created by the cloud session and must be pushable without review).
- If `feature/*` branches require review before merge, confirm the connected GitHub user (`wcjordan`) can open and satisfy the review requirement (e.g. they are a repo admin or approver).

To check in each repo:
1. Go to `Settings → Branches` on GitHub.
2. Confirm no branch protection rule matches `task/*`.
3. If a rule matches `feature/*`, note the required reviewers and confirm `wcjordan` can approve.

---

## Step 5: Switch the Config

Cloud planning is currently enabled. When setting up from scratch, enable it once all four routines are created and credentials are stored in Jenkins:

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
| Session starts but exits without a PR or questions comment | Session crashed; check the session transcript on `claude.ai/code/routines` | Review the transcript for errors; Majordomo queues the issue for planning again 12 hours after the session started |
| Issue is not planned again after its questions are answered | `needs-input` is still on the issue | Remove the label; the next Majordomo run (every 30 minutes) starts a new session |
| Session says it could not fetch its instructions | `raw.githubusercontent.com` is blocked by the environment's network access | Allow that host in the environment used by the routine |
