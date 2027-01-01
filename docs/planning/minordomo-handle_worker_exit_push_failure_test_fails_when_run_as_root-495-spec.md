# Make the handle-worker-exit push-failure tests work as root

Issue: #495. Epic key: `minordomo-handle_worker_exit_push_failure_test_fails_when_run_as_root-495`.

Two tests in `test/bats/handle-worker-exit.bats` make a push fail with `chmod 000 "$REMOTE"`. Root ignores file permissions, so in cloud sessions the push succeeds: one test fails and the other passes without testing a failed push. Only the tests are wrong; `shared/handle-worker-exit.py` needs no change.

Research: `docs/research/minordomo-handle_worker_exit_push_failure_test_fails_when_run_as_root-495/push-failure-tests.md`.

## Stage 1: Make the push fail without relying on file permissions

### Description

In `test/bats/handle-worker-exit.bats`, change the tests "writes report even when partial push fails" and "comment says work not saved when push fails":

- Replace `chmod 000 "$REMOTE"` with `mv "$REMOTE" "$REMOTE.away"`, so `origin` points at a missing path.
- Remove the `chmod 755 "$REMOTE"` lines. The remote does not need moving back: nothing later in these tests uses it, and each test has its own temp directory.
- In "writes report even when partial push fails", also assert that the push failed: `[[ "$output" == *"push-partial-work.sh failed"* ]]`. Without this, the test passes even when the push succeeds.

### Acceptance Criteria
- Neither test uses `chmod` to make the push fail.
- "writes report even when partial push fails" fails if the push succeeds.
- `bats test/bats/handle-worker-exit.bats` passes both as root and as a non-root user.
- `make test` passes.
- No files under `shared/` change.
