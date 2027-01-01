# Confirm the tests pass in a Claude Code cloud session

Issue: #459. Research: `docs/research/minordomo-confirm_the_tests_pass_in_a_claude_code_cloud_session-459/cloud-test-run.md`.

## Summary

`make test` already passes in a new cloud session once `shellcheck` and `bats` are installed: 518 bats tests, 2 min 25 s. The only blocker is that `test/run-all.sh` installs them with `brew`. This plan makes it use `apt-get` on Linux and documents the setup.

**Decision:** install from the repo rather than from the environment's setup script. It works in any environment, needs nothing saved by hand, and adds about 7 seconds to a new session.

No test may be skipped or weakened.

## Stage 1: Install test tools with apt-get on Linux

### Description

Move dependency installation out of `test/run-all.sh` into `test/install-deps.sh`, which `run-all.sh` calls in its "Dependencies" section. Keep the version lines `run-all.sh` prints.

For `shellcheck`, `bats` and `jq`, the script collects the missing commands and installs them together:

- **Nothing missing:** call no package manager.
- **`brew` available:** `brew install`, as now. The package for `bats` is `bats-core`.
- **`apt-get` available and running as root:** `apt-get update`, then `apt-get install -y`. The update is required because new sessions have no package lists. The package for `bats` is `bats`.
- **Otherwise:** exit non-zero, naming the missing tools and the command to install them. Never call `sudo`.

Keep the PyYAML check and its `pip3` install as they are.

Add bats tests using stub commands on a restricted `PATH`, so they never install anything. Make the root check replaceable through a stub `id`. Lint the new script in `test/shellcheck.sh`; the other `test/*.sh` files have existing findings and stay out of scope.

Add `__pycache__/` to `.gitignore`, because `make test` creates `shared/__pycache__/`. Leave `ci.yml` and the Dockerfile alone.

### Acceptance Criteria

- `test/run-all.sh` no longer calls `brew` directly
- Bats tests cover: nothing missing, `brew`, `apt-get` as root (update before install), `apt-get` as non-root, and neither available
- A failed install makes `make test` exit non-zero
- `test/install-deps.sh` passes shellcheck as part of `make test`
- `git status --porcelain` shows no `__pycache__` after `make test`
- No existing test is removed, skipped or weakened, and `make test` passes

## Stage 2: Document running the tests in a cloud session

### Description

Add `docs/setup/cloud-session-tests.md`, using the figures in the research notes (the research directory is deleted before the epic PR is ready, so copy what is needed and don't link to it). Cover:

- **Tools:** which are pre-installed, and which `make test` installs
- **Environment:** the Default environment works, with no setup script or variables
- **Network hosts:** `archive.ubuntu.com`, `security.ubuntu.com` and `download.docker.com` for `apt-get`, all on the default allowlist
- **Time:** about 2.5 minutes, plus about 7 seconds to install. This is over the Bash tool's 2-minute default, so ask for a 10-minute timeout
- **Limits:** nothing found that can't run
- **Optional setup script:** `apt-get update && apt-get install -y shellcheck bats`, which caches the tools. Say that a failing setup script can stop a session from starting
- **How to check:** the steps under "Check before merging" below, written for any branch

Link to it from the Testing section of `CLAUDE.md` (`AGENTS.md` is a symlink to it), and add it and `test/install-deps.sh` to the tree in `docs/GETTING_AROUND.md`.

The worker runs in Jenkins, so it must not claim that the second-session check has passed.

### Acceptance Criteria

- The new guide covers every item above
- `CLAUDE.md` links to it, and `docs/GETTING_AROUND.md` lists both new files
- The guide distinguishes what was measured from what still has to be checked
- `make test` passes

## Check before merging (done by a person)

A Jenkins worker can't do this. Do it **before merging the epic PR**, because Majordomo closes the issue after the merge.

1. Start a new cloud session with only `minordomo` selected, in the environment the worker will use.
2. Ask it to check out `feature/minordomo-confirm_the_tests_pass_in_a_claude_code_cloud_session-459`, run `make test` with a 10-minute timeout and no other setup, and comment on #459 with the result, the time taken and anything that couldn't run.
3. Merge if it passes.
