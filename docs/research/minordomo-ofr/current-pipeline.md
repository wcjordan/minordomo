# Current Pipeline — Where Beads Is Touched

## Identifier chains

The beads Story bead ID (`minordomo-ofr`) serves as the epic key everywhere:
- `feature/<EPIC_KEY>` — feature branch
- `task/<BEADS_TASK_ID>` — planning task branch (`BEADS_TASK_ID` = Plan bead ID, e.g. `minordomo-ofr.1`)
- `docs/planning/<EPIC_KEY>-spec.md` — spec doc path
- `docs/research/<EPIC_KEY>/` — research dir path
- `Beads-Task: <BEADS_TASK_ID>` — commit trailer (used by sweep to detect pushed stages)
- `epic-pr-state.sh`, `check-stage-pushed.sh`, `ensure-epic-pr.sh` — all use EPIC_KEY in branch names

## Scripts that call `bd` directly

| Script | Usage |
|---|---|
| `beads-write.sh` | Wraps bd with dolt pull/push; called by all write operations |
| `list-plan-beads.sh` | `bd list` filtered to `Plan:` titles |
| `list-story-beads.sh` | `bd list` filtered to `Story:` titles |
| `list-impl-tasks-ready.sh` | `bd ready` filtered to `Stage N:` titles with Story parent |
| `list-story-stage-tasks.sh` | `bd list --parent` filtered to `Stage N:` titles |
| `get-story-key.sh` | `bd show` to find Story bead, extract GH URL, return epic_key/issue/repo |
| `create-stage-beads.py` | `bd list --parent`, `beads-write.sh create`, `beads-write.sh dep add` |
| `check-bead-titles.py` | `bd list --all` |
| `publish-stage.sh` | `bd show` (verify in_progress), `beads-write.sh update --claim`, `beads-write.sh close` |
| `sweep-stale-tasks.sh` | `bd list --status=in_progress`, `beads-write.sh update --status open`, `beads-write.sh close` |
| `setup-workspace.sh` | `bd bootstrap`, `bd dolt show`, `bd dolt pull`, `bd show` (derive epic info), `bd list --parent --status=closed` |
| `pipeline-helpers.sh` | `beads_task_id_by_title` function uses `bd list` |
| `planner-error-exit.sh` | calls `beads-write.sh update --status open` |
| `apply-needs-input.sh` | calls `beads-write.sh update --status open` |
| `worker-error-exit.sh` | calls `beads-write.sh update --status open` |
| `check-work-needed.py` | calls `bd list`, `bd ready`, `bd show` via subprocess |

## Scripts that call `gh issue` / `gh pr` (not `gh api`)

These will need migration if the pipeline ever runs in cloud sessions where `gh issue` / `gh pr` are blocked:
- `list-new-issues.sh` — `gh issue list`
- `ensure-epic-pr.sh` — `gh issue view`, `gh pr create`
- `check-pr-merged.sh` — `gh pr list`
- `check-epic-pr-merged.sh` — `gh pr list`
- `epic-pr-state.sh` — `gh pr list`, `gh api` (the spec-doc check)
- `finalize-epic-pr.sh` — `gh pr edit`, `gh pr create`
- `sweep-stale-tasks.sh` — `gh pr list`, `gh issue comment`
- `post-gh-issue-comment.sh` — `gh issue comment`
- `apply-needs-input.sh` — `gh issue edit`, `gh issue comment`
- `pipeline-helpers.sh` (has_needs_input) — `gh issue view`
- `remove-planning-docs.sh` — `gh api` (already uses REST)

## Jenkinsfiles that use beads

- `majordomo/Jenkinsfile` — `bd bootstrap`, `bd dolt show`, `bd dolt pull`, `bd list`, `bd dolt push`, `python3 shared/check-bead-titles.py`
- `shared/agent-pipeline.Jenkinsfile` — `bd list`, `bd dolt pull`, `bd dolt push`; both worker and planning paths
- `minordomo-steps/Jenkinsfile` — `bd show`, `bd list`, `bd list`, `bd dolt pull`, `bd dolt push`
- `minordomo-sweep/Jenkinsfile` — `bd bootstrap`, `bd dolt pull`, `bd dolt push`

## Claim and state management

Current atomicity guarantee:
- Beads uses a Dolt DB, and writes (`bd update --claim`) are atomic transactions
- `disableConcurrentBuilds()` in `majordomo/Jenkinsfile` prevents concurrent Majordomo runs
- Stage claim (Majordomo step 8): (1) in-progress sibling check, (2) `bd update --claim`, (3) trigger Jenkins

Stale task detection:
- `sweep-stale-tasks.sh` reads `started_at` from `bd list --status=in_progress --json`
- Resets tasks older than 12 hours

## Ordering mechanism

Stage ordering is managed by beads dependency chain:
- `create-stage-beads.py` wires stage N to depend on stage N-1
- `bd ready` respects the dependency chain and returns stage N only after N-1 is closed
- `list-impl-tasks-ready.sh` wraps `bd ready`

## Container image

`minordomo-container-builder/Dockerfile` installs `bd` via GitHub releases. Removing beads means removing this install step and also the `bd bootstrap`/`bd dolt pull`/`bd dolt push` calls from all Jenkinsfiles.
