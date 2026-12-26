# Design Decisions — minordomo-ofr

Answers from the repo owner (wcjordan) on 2026-12-25 (GH issue #436, comment thread).

## D1: Epic key format

**Decision:** `<repo>-<slug>-<issue-number>`, e.g. `minordomo-replace_beads-436`.

Slug is derived from the issue title at ingestion time (lowercase, non-alphanumeric chars → `_`, de-duped).
Used in: `feature/<key>`, `task/<key>` (planning branch), `docs/planning/<key>-spec.md`,
`docs/research/<key>/`, commit trailer `Epic-Stage: <key>/<N>`.

**Script:** `shared/gh-epic-key.sh <repo> <issue-number> <title>` → prints the key.

## D2: Atomic claim (Option C chosen)

**Decision:** Dedicated `stage-in-progress` GH label. Apply it to claim, remove it to release.
Combined with `disableConcurrentBuilds()` in `majordomo/Jenkinsfile`, the race window is negligible.
Sweep job removes stale `stage-in-progress` labels (using label-application event timestamp from
the Events API).

## D3: Migration strategy

**Decision:** Read from both beads and GH issues, write to GH only. When Majordomo first touches
a beads-tracked task at a claim point, lazily migrate it: create GH issue state/checklist and
close the bead. Create a GH issue labeled `backlog` (the "migration-complete sentinel") to signal
when all beads are gone — after that issue is detected, bead reads stop and all bead-read code
can be removed.

The migration-complete sentinel is manually filed (or filed by the final stage of this epic) once
all pre-existing beads are confirmed migrated.

## D4: State label names

**Decision:** Use `state:` prefix for all state labels.

| Label | Meaning |
|---|---|
| `state:planning` | Planning agent launched or queued |
| `state:plan-awaiting-review` | Plan PR open, awaiting merge |
| `state:implementing` | Worker running stages |
| `state:awaiting-final-review` | All stages done; epic PR ready for review |
| `stage-in-progress` | A stage is actively being executed (claim lock) |
| `state:blocked-untrusted-edit` | Issue body was edited by a non-allowed user; pipeline is paused |
| `pipeline-ingested` | Replaces `beads-ingested`; set when a GH issue is taken into the pipeline |

Priority labels (`P0`–`P4`), `needs-input`, `skip`, `backlog` keep their current meaning.

GH label creation: labels must be created on each repo that the pipeline manages. Add a
`shared/ensure-gh-labels.sh` script to idempotently create all required labels.

## D5: Trust boundary

**Decision:** Verify via Events API before reading checklist.

Before acting on checklist state, fetch `GET /repos/{owner}/{repo}/issues/{number}/events`
(filtered to `issue_body_edited` or similar) and confirm the most recent body-edit was by a login
in `allowed_gh_users`.

If a non-allowed edit is detected: apply `state:blocked-untrusted-edit`, post a GH comment
explaining what happened, and skip processing. The pipeline resumes when an allowed user:
1. Reviews the edit and reverts or accepts it.
2. Removes `state:blocked-untrusted-edit` from the issue.
The comment should tell the reviewer exactly what to do.

## Identifier changes

| Old | New |
|---|---|
| `BEADS_TASK_ID` env (planning) | `EPIC_KEY` env |
| `BEADS_TASK_ID` env (worker) | `EPIC_KEY` + `STAGE_NUM` env |
| `task/<beads-plan-id>` branch | `task/<epic-key>` branch |
| `Beads-Task: <id>` commit trailer | `Epic-Stage: <epic-key>/<N>` |
| `partial/<task-id>-<sha>` branch | `partial/<epic-key>-<N>-<sha>` |
| Jenkins param `BEADS_TASK_ID` (planning job) | `EPIC_KEY` |
| Jenkins param `BEADS_TASK_ID` (worker job) | `EPIC_KEY` + `START_STAGE_NUM` |

## gh api REST requirement

The issue specifies all new GH calls must use `gh api` REST endpoints (not `gh issue`/`gh pr`),
because those are blocked in Claude cloud sessions. Existing scripts (`epic-pr-state.sh`, etc.)
that already use `gh issue`/`gh pr` are NOT migrated in this epic — they remain as-is. Only
net-new GH calls use `gh api`.

## Checklist format in GH issue body

A checklist appended to the original issue body after the plan PR merges:

```
---
## Implementation Stages

- [ ] Stage 1: Title of stage one
- [ ] Stage 2: Title of stage two
...
```

A stage is marked done by ticking `- [x]` via REST (`PATCH /repos/.../issues/{number}` with an
updated `body` field). The original issue text is preserved above the `---` separator.

## Per-stage identity in GH tracking

Each stage is identified by its 1-based index `N` in the checklist. The pipeline uses:
- `STAGE_NUM` env var (integer) for the current stage
- `Epic-Stage: <epic-key>/<N>` commit trailer (replaces `Beads-Task: <id>`)
- `check-stage-pushed.sh` checks both trailer formats during transition period
