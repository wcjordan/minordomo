# Beads inventory (as of a41306b, 2026-12-28)

Find what is left with:

```bash
git grep -niE '\bbd\b|beads?|BEADS|dolt' -- . ':!docs/planning' ':!docs/research'
```

## Who calls what

| Script | Live callers |
|---|---|
| `migrate-beads-epics.py` | `majordomo/Jenkinsfile`; named in Step 5 of `majordomo/system-prompt.md` |
| `list-story-beads.sh` | `migrate-beads-epics.py` only |
| `list-plan-beads.sh`, `list-impl-tasks-ready.sh`, `create-stage-beads.py`, `check-bead-titles.py` | none |
| `list-story-stage-tasks.sh` | `list-impl-tasks-ready.sh` only |
| `get-story-key.sh` | `setup-workspace.sh`, `sweep-stale-tasks.sh`, `list-impl-tasks-ready.sh` |
| `check-pr-merged.sh` | beads half of `sweep-stale-tasks.sh` only |
| `check-stage-pushed.sh` | beads half of `sweep-stale-tasks.sh` only; the GitHub half has its own inline copy of the check |
| `beads-write.sh` | `migrate-beads-epics.py`, `create-stage-beads.py`, `sweep-stale-tasks.sh`, `apply-needs-input.sh`, `planner-error-exit.sh` |
| `beads_task_id_by_title` | none |

`apply-needs-input.sh` is called by `claude-stop-hook.js`, `minordomo-step/system-prompt.md` and `minordomo-plan/system-prompt.md`.
`planner-error-exit.sh` is called by `minordomo-plan/system-prompt.md` only.

## Already done by #444 and #448

The issue lists these, but they need no change:

- `publish-stage.sh`, `push-partial-work.sh`, `worker-error-exit.sh`: no beads code left
- `check-work-needed.py`: already GitHub only; just stale wording ("Story") in its docstring
- `minordomo-steps/Jenkinsfile`: no `bd` calls or `BEADS_TASK_ID`
- `check-bead-titles.py` is no longer called from `majordomo/Jenkinsfile`
- `.claude/settings.json` does not exist; the `bd prime` hooks are only in `shared/agent-settings.json`
- Step 4 of the Majordomo prompt no longer uses `get-story-key.sh`
- `AGENTS.md` is a symlink to `CLAUDE.md`

## Things that look like beads but must stay

- **`epic-key:<key>` label lookup** in `resolve-epic-key.sh` and `setup-workspace.sh`. Epics migrated from beads use
  it for the rest of their life, and other repos may still have some open. It only calls GitHub.
- **`plan-pr-state.sh` matching on the base branch.** Only its comment mentions beads.
- **`gh auth setup-git` in `majordomo/Jenkinsfile`.** It sits next to the `bd` calls, but Majordomo Step 9 pushes from a
  clone without running it itself. In `minordomo-sweep/Jenkinsfile` only `bd` needed it.

## Where the sweep's GitHub half differs from `check-stage-pushed.sh`

If the commit list can't be read, the inline copy in the sweep treats the stage as not published, so it releases the
claim and the stage may be implemented twice. `check-stage-pushed.sh` returns 2 for that case and 1 for a missing branch.

## Rollout

- Jenkins jobs check out `main`, so nothing on the feature branch affects the live pipeline until the epic PR is merged.
- The image is built weekly or manually, and Jenkins doesn't build on push (README). New Jenkinsfiles work with the old
  image, so merging first and rebuilding later is safe. An image without `bd` would break the old Jenkinsfiles.
- Removing a Jenkins parameter needs no extra run; only added or renamed ones do.
- Beads data is also stored in the git ref `refs/dolt/data` on GitHub, which deleting `.beads/` does not remove.

## Tests

`make test` runs 392 bats tests, all passing at a41306b. shellcheck 0.12.0 reports a new warning (SC2337) in
`pre-bash-guard.sh`, unrelated to this epic; CI's version passes.

## The Jenkins planner

Added after wcjordan asked to delete it during plan review. `planning_mode` is `claude`, so it is not in use.

- Only the Jenkins planner uses `minordomo-plan/Jenkinsfile`, `minordomo-plan/system-prompt.md`,
  `planner-error-exit.sh` (which alone calls `post-gh-issue-comment.sh`), and the planning modes of
  `agent-pipeline.Jenkinsfile`, `bootstrap.sh` and `setup-workspace.sh`.
- `minordomo-plan/system-prompt-cloud.md` is fetched from `main` by the saved prompt of every routine, so its path is fixed.
- Majordomo falls back to `jenkins` when `planning_mode` is unset, so the prompt and the config must change together.
- `AGENT_ROLE` still matters after this: `pre-bash-guard.sh` blocks `git push` only when it is `worker`.
