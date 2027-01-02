Cloud sessions put a wrapper for `rm` first on `PATH`, which breaks tests that link `rm` into a stub-only `PATH`.

In a Claude Code cloud session, `type -P rm` returns a script under `~/.claude/`, not `/usr/bin/rm`. The script looks for the real `rm` later on `PATH`, so if a test links it into a mocks directory that is the only entry on `PATH`, it fails with `rm: command not found` and exit code 127. Look the tool up in the system directories instead: `PATH=/usr/bin:/bin type -P rm`. `setup` in `test/bats/install-deps.bats` does this.

Target document: `docs/setup/cloud-session-tests.md`.
