# Research: maintenance steps skipped over the usage limit

- `main()` in `shared/majordomo.py` has two `if usage_action == "exit":` blocks. The first, straight after step 3 (`usage_check`), returns 0, so step 4 (`step_requeue_and_advance`) never runs and the second block, after step 4, is unreachable.
- The second block is already correct: it writes the final log and returns `1 if errors else 0`. `step_requeue_and_advance` already runs both scripts even if the first fails, and records an error for each failure.
- Neither script uses Claude, so running them over the limit costs no usage. Both honour `MAJORDOMO_DRY_RUN`.
- The schedule check's early exit is separate and intended: outside the schedule nothing runs.
- "Maintenance steps" means only the two step 4 scripts. Ingestion, planning, checklists, workers, finalizing and closing epics (steps 5-10) stay skipped over the limit.
- `docs/agent-workflow-spec.md`, "Idle Skip", says the script "does nothing" when the usage limit is reached, which contradicts the run sequence in the same file.

## Checked in a scratch copy

- With the first block removed, all of `test/bats/majordomo.bats` passes, including draft tests for: both scripts run; `requeue-planning.sh` fails; `advance-finished-epics.sh` fails.
- With the original code, all three draft tests fail.

## Test gotcha

Bats does not fail a test on a `! command` line unless it is the last line of the test. The existing test ends with `! grep -qF "POST" "$GH_CALLS"`, so new assertions must go above it.
