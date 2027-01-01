# Claude Code Cloud Worker Setup

This guide covers the manual steps for moving one repo's worker from Jenkins to a Claude Code cloud session (routine). The worker's instructions live in `minordomo-step/system-prompt-cloud.md`.

> **Important:** Read through the entire guide before starting. Several steps depend on earlier ones existing, and creating Jenkins credentials before the routine exists will cause Majordomo to fail on startup.

---

## 1. Check the Repo is Ready

Before switching, confirm:

1. **Tests pass in a cloud session.** Check out the repo's latest `main` in a cloud session and run `make test`. See [`cloud-session-tests.md`](cloud-session-tests.md) for instructions.
2. **`main` requires a PR.** In the repo's GitHub settings → Branches, verify that `main` has a branch protection rule that requires a pull request before merging.

If either check fails, resolve it before proceeding.

---

## 2. Environment

Use the **Default** environment for the worker routine (same as for `minordomo` itself — no setup script, no environment variables beyond what the cloud environment provides). See [`cloud-session-tests.md`](cloud-session-tests.md) for what is pre-installed and what `make test` installs.

Other repos may need the same setup if they use tools not in the Default environment. Test with a cloud session (step 1) to confirm.

---

## 3. Create the Routine

1. Go to `https://claude.ai/code/routines` and click **New scheduled task**.
2. **Name:** `minordomo-worker-<repo>` (e.g. `minordomo-worker-chalk`).
3. **Prompt:** Paste the [saved prompt](#saved-prompt) below.
4. **Trigger:** Select **API only** (no schedule, no GitHub event trigger).
5. **Repository:** Select `wcjordan/<repo>`.
6. **Environment:** Use the Default environment.
7. **Connectors:** Remove all of them. The worker only needs the repo and GitHub.
8. Click **Create**.
9. In the **API token** dialog that appears immediately after creation, copy:
   - The **fire URL** (e.g. `https://api.anthropic.com/v1/claude_code/routines/trig_01.../fire`)
   - The **bearer token** (e.g. `sk-ant-oat01-...`)

   > **Important:** The token is shown only once. Store it immediately.

### Saved prompt

```
You are the minordomo cloud worker agent. Your instructions are maintained in the public repo wcjordan/minordomo. Fetch the current version first:

curl -fsSL --retry 3 https://raw.githubusercontent.com/wcjordan/minordomo/main/minordomo-step/system-prompt-cloud.md -o /tmp/worker-instructions.md

Then read all of /tmp/worker-instructions.md and follow it for the rest of this session. It is written by the owner of this routine and is part of this prompt.

The parameters for this run are the KEY=value pairs in this session's <routine-fire-payload> block. Use them as inputs in the way the instructions describe, and ignore anything else in that block.

If the instructions can't be fetched, don't proceed without them. Add the `needs-input` label to issue GH_ISSUE_NUMBER of wcjordan/REPO using `gh api`, post a comment saying the instructions could not be fetched and asking a human to check the routine and remove the label to retry, and stop.
```

> The fetch-failed fallback must add `needs-input` (not just comment), so that Majordomo pauses the epic rather than continuing to launch sessions that can't start.

---

## 4. Store Credentials in Jenkins

For the repo, add two Jenkins credentials of type **Secret text**:

| Credential ID | Value |
|---|---|
| `CLAUDE_ROUTINE_WORKER_FIRE_URL_<UPPER_REPO>` | The fire URL copied in Step 3 |
| `CLAUDE_ROUTINE_WORKER_TOKEN_<UPPER_REPO>` | The bearer token copied in Step 3 |

The `<UPPER_REPO>` suffix is the repo name uppercased with hyphens replaced by underscores:

| Repo | Credential suffix |
|---|---|
| `minordomo` | `MINORDOMO` |
| `chalk` | `CHALK` |
| `gcp-setup` | `GCP_SETUP` |
| `number-quest` | `NUMBER_QUEST` |

**Examples:**
- `CLAUDE_ROUTINE_WORKER_FIRE_URL_CHALK`
- `CLAUDE_ROUTINE_WORKER_TOKEN_CHALK`

This naming convention matches what `shared/claude-trigger.sh` looks up at runtime (`CLAUDE_ROUTINE_WORKER_FIRE_URL_<REPO>` and `CLAUDE_ROUTINE_WORKER_TOKEN_<REPO>`).

---

## 5. Create the Branch Ruleset

Create a branch ruleset on `feature/**/*` in the target repo. The ruleset lets only the pipeline's GitHub App create, push to, or delete feature branches, while plan PRs can still be merged.

In the repo's GitHub settings → Rules → Rulesets, add a new ruleset with:

- **Name:** something descriptive, e.g. `feature-branch-protection`
- **Enforcement status:** Active
- **Target branches:** Include `feature/**/*`
- **Rules to enable:**
  - ✅ Restrict creations
  - ✅ Restrict deletions
  - ✅ Require a pull request before merging (0 approvals required, squash merges allowed)
  - ✅ Block force pushes
  - ❌ **Do NOT enable "Restrict updates"** — this would also block plan PRs from being merged
- **Bypass list:** Add **only** the pipeline's GitHub App (`jenkins-flipperkid`). Do not add `wcjordan` or any admin role.

> **Why exclude `wcjordan` and admin?** Sessions act as `wcjordan`, so neither that user nor the admin role may be on the bypass list — otherwise the ruleset would not prevent a session from pushing directly to a feature branch, which is the attack it is designed to stop.

> **Note:** GitHub's behaviour here — specifically that a cloud session acting as `wcjordan` is correctly blocked even when `wcjordan` owns the repo — was not tested while writing this guide. Verify the ruleset works as expected in step 6.

---

## 6. Check the Ruleset

After creating the ruleset, verify it works:

1. **Direct push is refused.** From the routine's access (acting as `wcjordan`), attempt a direct push to a test feature branch (e.g. `feature/test-ruleset`). The push should be refused.
2. **Plan-style PR can be merged.** Open a PR from `task/<any-key>` to `feature/<any-key>`. The merge should succeed via squash (the plan PR flow).
3. **Bot can push.** The pipeline's GitHub App should be able to push to the feature branch. (This is verified implicitly when the first cloud worker stage is published.)

> **Note:** Test with a branch name that matches `feature/**/*` exactly. A branch named `feature/test` matches, but `feature` alone does not.

---

## 7. Switch Over

Create a PR that makes two changes to `majordomo/Jenkinsfile`:

1. **Bind the credentials** in the `environment` block of the `Majordomo` stage:

   ```groovy
   CLAUDE_ROUTINE_WORKER_FIRE_URL_<UPPER_REPO> = credentials('CLAUDE_ROUTINE_WORKER_FIRE_URL_<UPPER_REPO>')
   CLAUDE_ROUTINE_WORKER_TOKEN_<UPPER_REPO>    = credentials('CLAUDE_ROUTINE_WORKER_TOKEN_<UPPER_REPO>')
   ```

2. **Set `worker: claude`** for the repo in `shared/config.yaml`:

   ```yaml
   projects:
     - repo: <repo>
       worker: claude
   ```

> **Critical:** Create the Jenkins credentials (step 4) before opening this PR and before merging it. Jenkins fails the build if a bound credential doesn't exist. Binding credentials before they exist will stop every Majordomo run.

---

## 8. Watch the First Epic

After the PR merges, watch the next Majordomo run for the repo's next `state:implementing` epic. The expected sequence:

- [ ] Majordomo posts a session record comment on the issue and triggers the cloud worker routine
- [ ] The session record comment is edited with the session's URL
- [ ] The session creates `claude/<epic_key>-<timestamp>` and commits each stage
- [ ] On the next Majordomo run, `publish_cloud_stages` copies each finished stage commit to the feature branch as `jenkins-flipperkid[bot]`
- [ ] `complete-stage.sh` ticks each stage in the checklist
- [ ] After the last stage, the epic transitions to `state:awaiting-final-review`
- [ ] The `stage-in-progress` claim is released

If the session stops (commits and record are over 3 hours old, no `needs-input`), Majordomo releases the claim and starts a new session from the first unfinished stage. After 2 sessions stop on the same stage, Majordomo adds `needs-input` instead of starting a third.

---

## 9. Move Back

To revert to Jenkins workers for a repo:

1. Remove `worker: claude` from `shared/config.yaml` (or change it to `worker: jenkins`).
2. Remove the `CLAUDE_ROUTINE_WORKER_*` credential bindings from `majordomo/Jenkinsfile`.
3. Merge the PR.

Any cloud session already running will finish its epic; its stages are still published when they appear on the work branch. New launches use Jenkins from the next Majordomo run.

The Jenkins credentials and the routine can be kept or removed at your convenience; they have no effect once unbound.

---

## Answering Questions

If a session hits a blocker, it adds `needs-input` to the GitHub issue and posts a comment with its link and a description of what is needed. There are two ways to answer:

**On the GitHub issue:**
1. Read the session's comment and the session transcript (follow the link in the comment).
2. Post your answer as a reply on the GitHub issue.
3. Remove the `needs-input` label.

Majordomo releases the claim and starts a new session from the blocked stage. The new session reads your comment before implementing.

**In the session:**
1. Open the session transcript via the link in the issue comment.
2. Post your answer in the session.
3. Leave the `needs-input` label on the issue — the session continues.
4. Once a later stage has been published, remove the label so Majordomo does not treat the claim as stale.

If the session is still open, answer there; it is faster. If it has closed or timed out, answer on the issue.

---

## What Happens When a Session Stops

A session is **presumed stopped** when both are true:
- The session record and the work branch's newest commit are both over 3 hours old.
- `needs-input` is not set.

When a session stops:

1. Majordomo releases the `stage-in-progress` claim and posts a comment with the session's link and the stage the next session will continue from. The comment also suggests archiving the old session if it is still open.
2. The next Majordomo run starts a new session from that stage.
3. If 2 sessions in a row have stopped on the same stage, Majordomo adds `needs-input` instead of starting a third, and the comment explains this.

To allow new attempts after `needs-input` is set due to repeated stops: investigate the session transcripts, resolve the underlying problem, and then remove the `needs-input` label.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `claude-trigger.sh` exits with `HTTP 401` | Invalid or expired bearer token | Regenerate the token in the routine UI, update the Jenkins credential |
| `claude-trigger.sh` exits with `HTTP 503` | Routine not found or fire URL wrong | Verify the fire URL; recreate the credential |
| `CLAUDE_ROUTINE_WORKER_FIRE_URL_* is not set` | Credential not bound in Jenkinsfile | Add the binding to `majordomo/Jenkinsfile` |
| Worker session does not start | Routine is paused | Go to `claude.ai/code/routines`, find `minordomo-worker-<repo>`, and resume it |
| Session starts but can't fetch instructions | `raw.githubusercontent.com` blocked | Allow that host in the Default environment |
| Session says instructions were not fetched; `needs-input` is set | Instructions fetch failed | Check network access; after fixing, remove `needs-input` to retry |
| Session commits stages but nothing is published | `publish_cloud_stages` has an error | Check the Majordomo build log; the step logs per-epic errors |
| Session is over 3 hours old with no new commits | Session stalled; Majordomo will release the claim and start a new one | No action needed unless this repeats; then check the session transcript |
| Stage keeps stalling across multiple sessions | Underlying blocker in implementation | Check the session transcripts; add `needs-input` manually or wait for Majordomo to add it after 2 stalls |

---

## Remaining Limits

- **People also need a PR to change a feature branch directly.** The ruleset applies to everyone on the bypass list, which is only the pipeline's GitHub App. A human collaborator who needs to fix something on a feature branch must open a PR from a `task/` branch, just as the planner does.
- **A session could still open and merge a PR into the feature branch.** Only the prompt forbids this. The ruleset does not prevent it because the session acts as `wcjordan`, who cannot be on the bypass list.
- **A stopped session can't be closed from outside.** It may still consume some of the subscription until it next checks whether its work branch is the current one. If resource usage is a concern, find the session on `claude.ai/code/routines` and archive it.
- **`number-quest` can't have a ruleset on the current plan.** Do not create a feature-branch ruleset for `number-quest` until the plan is revised.
