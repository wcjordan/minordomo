# Majordomo skips its maintenance steps when over the usage limit

Issue: #468

Over the weekly usage limit, `shared/majordomo.py` returns before running `requeue-planning.sh` and `advance-finished-epics.sh`. Both should run, and the run should then stop before ingesting or launching anything. See `docs/research/minordomo-majordomo_skips_its_maintenance_steps_when_over_the_usage_limit-468/usage-limit-exit.md`.

## Stage 1: Run the maintenance steps when over the usage limit

### Description

**`shared/majordomo.py`:** in `main()`, delete the `if usage_action == "exit":` block between step 3 and step 4. Keep the one after step 4 ("Stop here if usage over limit"): it already returns 1 if there were errors. Don't change the schedule check's early exit, or which later steps are skipped.

**`test/bats/majordomo.bats`:**

- In "over usage limit: exits 0, nothing launched or ingested", replace the `requeue-planning.sh` and `advance-finished-epics.sh` mocks with ones that record that they ran (e.g. by touching a file in `$BATS_TEST_TMPDIR`), and assert that both did. Correct the comment that says they run "after usage check passes".
- Add over-the-limit tests where each script in turn exits 1. In each, assert that the run exits 1 with status `failure`, the other script still ran, and `poll_gh_issues` did not run.
- Keep `! grep -qF "POST" "$GH_CALLS"` as the last line of any test that uses it. Bats ignores a failing `!` line anywhere else.

**Docs:**

- `docs/agent-workflow-spec.md`: "Idle Skip" says the script does nothing when the usage limit is reached. Say that it runs only the two maintenance scripts, and exits 1 if either fails. In the run sequence, say on `usage_check` that over the limit the run stops after step 4.
- `docs/WORKFLOWS.md`, "When Majordomo Runs": say in item 2 that over the limit the run stops after item 3.

### Acceptance Criteria

- Over the limit, `requeue-planning.sh` and `advance-finished-epics.sh` both run, and nothing is ingested or launched
- Over the limit, the run exits 0 if both scripts succeed, and 1 if either fails
- The over-the-limit tests check that both scripts ran, and fail if the early return is put back
- Outside the schedule, still nothing runs
- `docs/agent-workflow-spec.md` and `docs/WORKFLOWS.md` match this behavior
- `make test` passes
