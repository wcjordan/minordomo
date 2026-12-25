# Research: Run Planning Agent in Claude Code Cloud Sessions

## Current Planning Pipeline Flow

1. **Majordomo Step 5** selects an open plan bead and calls `shared/jenkins-trigger.sh minordomo-plan <beads_task_id>`.
2. The **Jenkins job** (`minordomo-plan/Jenkinsfile`) loads `shared/agent-pipeline.Jenkinsfile`, which:
   - Sources `shared/bootstrap.sh planning` → sets up env, copies Claude settings/hooks, clones target repo, checks out task branch
   - Runs `claude -p <system-prompt>` or `run-claude.sh` for interactive mode
   - After the run: reports token usage, runs `notify-pr-discord.js`, syncs beads
3. The **planning agent** (`minordomo-plan/system-prompt.md`):
   - Reads beads task (bd show)
   - Fetches GH issue (gh issue view)
   - Loads/saves research notes
   - Asks questions (apply-needs-input.sh → resets bead to open) or writes spec doc and opens PR (gh pr create)
   - Does NOT close the bead; Majordomo Step 6 closes it after the plan PR merges

## Claude Cloud Session API (Routine Fire)

Endpoint: `POST https://api.anthropic.com/v1/claude_code/routines/<trigger-id>/fire`

Headers:
```
Authorization: Bearer <token>
anthropic-beta: experimental-cc-routine-2026-04-01
anthropic-version: 2023-06-01
Content-Type: application/json
```

Body: `{"text": "<freeform context, treated as untrusted, wrapped in <routine-fire-payload>>"}`

Response:
```json
{
  "type": "routine_fire",
  "claude_code_session_id": "session_01...",
  "claude_code_session_url": "https://claude.ai/code/session_01..."
}
```

Key constraints:
- Fire text arrives in a `<routine-fire-payload>` block; the routine's saved prompt must explicitly reference it
- Each task has its own trigger ID (in the fire URL) and bearer token
- Token is shown ONCE at creation; store it securely (Jenkins credential)
- Beta header: `experimental-cc-routine-2026-04-01`; API may change

## Key Design Decisions

### Routine scope: one per target repo
Chose **one routine per target repo** (5 routines: minordomo, chalk, gcp-setup, forester, number-quest) because:
- Single-repo sessions auto-load the target repo's CLAUDE.md and `.claude/settings.json`
- Multi-repo sessions don't load any repo's hooks or permission rules
- 5 routines is manageable; each has the same saved prompt (copy of system-prompt-cloud.md)

### How the planner gets its instructions and guardrails
- **Saved routine prompt** = the cloud planner system prompt (copy from `minordomo-plan/system-prompt-cloud.md`)
- **Fire payload** = per-run parameters: BEADS_TASK_ID, EPIC_KEY, REPO, FEATURE_BRANCH, GH_ISSUE_NUMBER
- **Safety rules** = inline in the cloud planner prompt (no force push, no rebase, no sudo, etc.)
- **Plugin approach** deferred to future; inline rules suffice for V1

### Branch naming
Docs say cloud sessions default to `claude/` prefix. The cloud planner prompt must explicitly instruct Claude to push to `task/<BEADS_TASK_ID>` instead.

### Session does not touch beads
The cloud session cannot access the beads DB (which lives in the minordomo repo, not the target repo). Therefore:
- The session never reads or writes beads
- Majordomo claims the bead BEFORE firing the routine (Step 5, same as today)
- For needs-input: session adds label + posts comment, then exits; bead stays in_progress
- The sweep job detects in_progress plan beads with `needs-input` and resets them quickly (enhanced sweep logic, not the 12h stale timer)
- For happy path: session pushes spec + creates plan PR, exits; Majordomo Step 6 detects merged PR and closes bead

### Duplicate planner prevention
- Bead is in_progress (claimed by Majordomo before firing)
- Majordomo Step 5 only looks at OPEN plan beads → cannot trigger a second session while the first is in_progress
- If the session dies: bead stays in_progress → sweep job resets it → new session triggered after user answers

### Needs-input path (V1)
No in-session answering in V1. The flow:
1. Session asks questions on the issue (via `gh api`), adds `needs-input`, exits
2. Bead stays in_progress
3. Enhanced sweep job: on each run (every 4h), checks in_progress PLAN beads for `needs-input`; if found, resets bead to open immediately (no 12h wait)
4. User answers on issue, removes `needs-input`
5. Majordomo next run sees open plan bead → triggers new session
6. Max delay: ~4h (sweep interval) instead of 12-16h

In-session answering (the user opens the session URL and responds) is a future enhancement.

### gh api vs gh issue/pr
Cloud sessions block `gh issue view`, `gh pr create`, etc. Use `gh api` REST calls:
- View issue: `gh api repos/wcjordan/<repo>/issues/<number>`
- View comments: `gh api repos/wcjordan/<repo>/issues/<number>/comments`
- Add label: `gh api repos/wcjordan/<repo>/issues/<number>/labels -f labels[]=needs-input`
- Post comment: `gh api repos/wcjordan/<repo>/issues/<number>/comments -f body="..."`
- Create PR: `gh api repos/wcjordan/<repo>/pulls -f title="..." -f body="..." -f head="..." -f base="..."`
- List PRs: `gh api "repos/wcjordan/<repo>/pulls?head=wcjordan:<branch>&state=open"`

### PR and commit attribution
PRs and commits come from the connected GitHub user (wcjordan), not the bot. This is acceptable because:
- Plan PRs already go to `feature/<epic>` branches, not main
- `check-pr-merged.sh` looks for PRs by head branch name (`task/<beads_task_id>`), not by author → still works
- Branch protection on main doesn't affect task→feature PRs
- Discord notification: plan PRs (task→feature) don't trigger Discord; feature→main PRs are notified by Majordomo Step 9 → not affected

### Jenkins credentials naming
Per-repo credentials:
- `CLAUDE_ROUTINE_FIRE_URL_MINORDOMO`, `CLAUDE_ROUTINE_TOKEN_MINORDOMO`
- `CLAUDE_ROUTINE_FIRE_URL_CHALK`, `CLAUDE_ROUTINE_TOKEN_CHALK`
- etc. (uppercase repo name)

The trigger script reads: `CLAUDE_ROUTINE_FIRE_URL_${REPO_UPPER}` and `CLAUDE_ROUTINE_TOKEN_${REPO_UPPER}` from environment.

### Failure to start
If `claude-trigger.sh` fails (HTTP error):
- The bead was never claimed (Majordomo claims AFTER a successful trigger)
- Majordomo logs the error, the bead stays open
- Next Majordomo run retries automatically (no intervention needed)

If the session dies after being claimed:
- Bead stays in_progress
- If `needs-input`: sweep job resets in <4h (enhanced logic)
- If no `needs-input`: sweep job resets after 12h stale check
- After reset, Majordomo retries on next run

## Files Changed

### New files
- `shared/claude-trigger.sh` — fires a cloud routine via API
- `minordomo-plan/system-prompt-cloud.md` — cloud-adapted planning agent instructions
- `docs/setup/claude-cloud-planner-setup.md` — manual setup guide

### Modified files
- `shared/config.yaml` — add `planning_mode: jenkins` default
- `majordomo/system-prompt.md` — Step 5: check planning_mode and use appropriate trigger
- `shared/sweep-stale-tasks.sh` — fast-reset plan beads with needs-input
- `test/bats/` — new tests for claude-trigger.sh and sweep changes
- `docs/GETTING_AROUND.md` — mention cloud planner option
