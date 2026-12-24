# Implementation Plan: Remove references in docs to the way things used to work

GH Issue: https://github.com/wcjordan/minordomo/issues/429

## Overview

Recent pipeline changes (workers no longer push or close beads, `publish-stage.sh` does it; Step 2 and Step 10 added to Majordomo; usage limits and failure handling implemented) left several doc sections describing outdated behavior. This epic removes or corrects those references across `docs/agent-workflow-spec.md`, `docs/FUTURE_WORK.md`, and `README.md`.

---

## Stage 1: Fix agent-workflow-spec.md to reflect current pipeline behavior

### Description

`docs/agent-workflow-spec.md` has two sections that describe how the pipeline used to work:

1. **Worker Agent section** says "The worker job pushes it, closes the beads Stage task" — but workers now commit locally only; `shared/publish-stage.sh` handles pushing, squash-into-one-commit, Stage bead closing, and PR management. CLAUDE.md's Hard Rules already document this correctly, so there is precedent for how to phrase it.

2. **Majordomo Run Sequence (Steps 1–9)** at the bottom of the doc has a completely wrong step mapping. The old mapping had steps 3, 6, and 7 as "removed/reserved" and only went to 9. The current system prompt has 10 steps with a different numbering: Step 2 is "Check Schedule and Usage Limits" (new), Step 10 is "Close Completed Epics After Feature PR Merges" (new), and the removed/reserved steps are 4 (Sync PR Merge Status, skipped) and 7 (Promote Tasks, skipped).

Changes:
- Fix Worker Agent section: workers commit locally; `publish-stage.sh` does the push, squash, and bead close
- Fix Stage Publishing section to mention squash-into-one-commit behavior
- Fix Majordomo Run Sequence summary: update from old Steps 1–9 mapping to current Steps 1–10 mapping, with the correct description for each step

### Acceptance Criteria
- Worker Agent section accurately describes worker/publish-stage.sh split of responsibilities
- Majordomo Run Sequence correctly lists all 10 current steps with their actual descriptions
- Removed/skipped steps (4 and 7) are noted as skipped, consistent with how the system prompt describes them
- No references remain to the old step numbering (3=removed, 6=reserved, 7=reserved)

---

## Stage 2: Prune FUTURE_WORK.md and update README.md

### Description

`docs/FUTURE_WORK.md` contains two sections describing features that are now fully implemented:

1. **"Usage Limits & Scheduling"** — Majordomo Step 2 now reads pre-run schedule and usage check results from `/tmp/schedule-check.json` and `/tmp/usage-check.json`. The whole section is implemented and should be removed.

2. **"Failure Handling & Recovery"** — The three main sub-cases are all implemented:
   - Worker Crash / Needs Input: `shared/apply-needs-input.sh` protocol
   - Jenkins Crash (Sweep Job): `minordomo-sweep/Jenkinsfile` runs every 4 hours
   - Planning Agent Failure: `shared/planner-error-exit.sh` protocol
   The "Partial / Silent Failure" sub-section is a process note (PR review), not a planned feature. The whole section should be removed.

3. **"Spec Evolution"** — still future work; keep unchanged.

`README.md` says: "Planned future work (usage limits, spec evolution, failure handling) is captured in `docs/FUTURE_WORK.md`". Remove "usage limits" and "failure handling" since those are now implemented, leaving only "spec evolution".

Changes:
- Delete "Usage Limits & Scheduling" section from `docs/FUTURE_WORK.md`
- Delete "Failure Handling & Recovery" section from `docs/FUTURE_WORK.md`
- Update `README.md` to remove references to usage limits and failure handling as future work

### Acceptance Criteria
- `docs/FUTURE_WORK.md` no longer contains "Usage Limits & Scheduling" or "Failure Handling & Recovery" sections
- `docs/FUTURE_WORK.md` retains the "Spec Evolution" section and "Other Considerations" section unchanged
- `README.md` only lists "spec evolution" as planned future work (or removes the sentence if it becomes inaccurate)
- No other content in `docs/FUTURE_WORK.md` or `README.md` is changed
