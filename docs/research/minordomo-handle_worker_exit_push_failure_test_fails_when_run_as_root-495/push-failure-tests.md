# Push-failure tests in handle-worker-exit.bats

Measured on `main` at d2063d0 in a cloud session running as root.

- Two tests make the remote unusable with `chmod 000 "$REMOTE"`, then restore it with `chmod 755`:
  - "writes report even when partial push fails" passes as root, but the push succeeds, so it tests nothing.
  - "comment says work not saved when push fails" fails as root.
- These are the only tests under `test/` that rely on file permissions to cause a failure. The other `chmod` calls are `chmod +x` on mocks.
- `shared/handle-worker-exit.py` is correct. When `push-partial-work.sh` exits non-zero it prints `WARNING: push-partial-work.sh failed: ...` to stderr (which bats `run` includes in `$output`) and puts `saving failed` in the comment.
- `push-partial-work.sh` contacts the remote only in its final `git push`. Its "anything to save?" check uses the local `origin/<feature>` ref, so moving the remote away makes the push itself fail.

## Prototype

Replaced `chmod 000 "$REMOTE"` with `mv "$REMOTE" "$REMOTE.away"`, dropped the `chmod 755` lines, and asserted the warning in the first test. Nothing after the push in either test uses `$REMOTE`, and each test has its own `$BATS_TEST_TMPDIR`, so the remote need not be moved back.

- `handle-worker-exit.bats` passed as root and as `nobody`.
- `make test` passed as root (9 sections passed, 0 failed).

The prototype was not committed.
