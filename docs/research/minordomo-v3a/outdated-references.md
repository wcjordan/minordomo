# Outdated Documentation References

Research for minordomo-v3a: identifying documentation that references old behavior.

## Background

Recent pipeline changes (PRs #403, #425, #428) introduced:
1. Workers commit locally but never push; `publish-stage.sh` handles pushing, squash, PR management, and bead closing
2. Multi-step worker job (`minordomo-steps`) runs all stages in one Jenkins run
3. One PR per epic (not one per stage)
4. Idle Majordomo skip (`check-work-needed.py`)
5. Step 10 added to Majordomo: "Close Completed Epics After Feature PR Merges"
6. Step 2 added to Majordomo: "Check Schedule and Usage Limits"

## Outdated References Found

### docs/agent-workflow-spec.md — Worker Agent Section

Current (wrong):
> "Workers implement each stage as one commit on the feature branch. **The worker job pushes it, closes the beads Stage task**, and keeps a single draft PR from the feature branch to the base branch."

Reality:
- Workers commit locally but DO NOT push
- `shared/publish-stage.sh` does the pushing, squash-into-one-commit, PR opening/management, and Stage bead closing
- This is documented correctly in CLAUDE.md ("Hard Rules") but not in agent-workflow-spec.md

### docs/agent-workflow-spec.md — Majordomo Run Sequence

The summary at the bottom says "Steps 1-9" with this mapping:
```
1. Load config
2. Ingest new GH Issues
3. *(removed: worker job closes Stage tasks)*
4. Check for open Planning Tasks
5. Plan Approval Spinoff
6. *(reserved)*
7. *(reserved)*
8. Launch worker
9. Finalize feature→main PRs
```

The actual current steps (from majordomo/system-prompt.md):
```
1. Load and Validate Configuration
2. Check Schedule and Usage Limits
3. Poll GitHub Issues → Create Beads Tasks
4. Sync PR Merge Status (skipped)
5. Evaluate Planning Tasks
6. Plan Approval Spinoff
7. Promote Implementation Tasks to Ready (skipped)
8. Launch Worker Agent
9. Finalize Feature → Main PRs for Completed Stories
10. Close Completed Epics After Feature PR Merges
```

### docs/FUTURE_WORK.md — Implemented Sections

**"Usage Limits & Scheduling"** — now implemented in Step 2 (reads from `/tmp/schedule-check.json` and `/tmp/usage-check.json`). Should be removed from FUTURE_WORK.md.

**"Failure Handling & Recovery"** — the main items are implemented:
- Worker Crash / Needs Input: `shared/apply-needs-input.sh` protocol exists
- Jenkins Crash (Sweep Job): sweep job is implemented and running
- Planning Agent Failure: `shared/planner-error-exit.sh` protocol exists

The "Partial / Silent Failure" sub-section (PR review catches behavioral issues) is a process note, not future work.

**"Spec Evolution"** — still future work; keep this section.

### README.md

Says: "Planned future work (usage limits, spec evolution, failure handling) is captured in `docs/FUTURE_WORK.md`"

Both "usage limits" and "failure handling" are now implemented. Should update to: "Planned future work (spec evolution) is captured in `docs/FUTURE_WORK.md`"

## Changes Needed

1. **docs/agent-workflow-spec.md**:
   - Fix Worker Agent section: workers commit locally; `publish-stage.sh` handles push/close/PR
   - Fix Majordomo Run Sequence summary: update from old 9-step mapping to current 10-step mapping

2. **docs/FUTURE_WORK.md**:
   - Remove "Usage Limits & Scheduling" section (implemented)
   - Remove "Failure Handling & Recovery" section (implemented)
   - Keep "Spec Evolution" section

3. **README.md**:
   - Remove "usage limits" and "failure handling" from future work mention
