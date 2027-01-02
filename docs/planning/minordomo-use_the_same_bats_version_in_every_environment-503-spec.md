# Use the same bats version in every environment

Issue: #503. Research: `docs/research/minordomo-use_the_same_bats_version_in_every_environment-503/pinned-bats.md`

## Goal

`make test` uses one fixed bats version (1.13.0) in cloud sessions, CI, Jenkins and macOS. The version is set in one file.

## Decisions

- **Version file:** a new `test/bats-version.sh` holds the version and its commit, and works out the install directory. Variables are named `PINNED_BATS_*`, because bats uses `BATS_*` itself.
- **Download:** `git fetch --depth 1` of the commit from `https://github.com/bats-core/bats-core`, never of the tag. Git checks the content against the commit, and the script confirms that `HEAD` is that commit before installing.
- **Location:** `${XDG_CACHE_HOME:-$HOME/.cache}/minordomo/bats-<commit>`. This needs no root, leaves the system's bats alone, is outside the repo and is kept between runs. A new commit gets a new directory.
- **A system bats that is already 1.13.0 is used as it is**, so nothing is downloaded.
- **If the download fails, `make test` stops** with a clear message. Carrying on with another version would bring back the problem this epic fixes. Only the first run on a machine needs the network.
- **The Jenkins image is not changed.** Other repos may use its bats, and `make test` installs the fixed version there too.
- **`test/run-bats.sh` is not changed.** It uses the `bats` on `PATH`; `test/run-all.sh` sets `PATH`.

## Out of scope

Fixing the versions of `shellcheck` and `jq`.

## Stage 1: Install and use the fixed bats version in make test

### Description

**`test/bats-version.sh` (new, meant to be sourced):** set these, with a comment explaining how to change the version:

- `PINNED_BATS_VERSION=1.13.0`
- `PINNED_BATS_COMMIT=3bca150ec86275d6d9d5a4fd7d48ab8b6c6f3d87`
- `PINNED_BATS_DIR`, the location given under Decisions

It needs `# shellcheck disable=SC2034`. Add it to the list in `test/shellcheck.sh`.

**`test/install-deps.sh`:**

- Source the version file. Handle bats separately, and remove it from the brew/apt list, the package name mapping and the header comment. `shellcheck` and `jq` keep their current behaviour.
- Skip the bats install if `$PINNED_BATS_DIR/bin/bats` is executable, or if `bats --version` prints exactly `Bats $PINNED_BATS_VERSION`.
- Otherwise, in a temporary directory next to `PINNED_BATS_DIR`: `git init`, fetch the commit, check out `FETCH_HEAD`, and compare `git rev-parse HEAD` with the commit. Then move the directory into place, replacing an incomplete one. Remove the temporary directory on any exit.
- Set `GIT_TERMINAL_PROMPT=0` so that git can't wait for input.
- If any step fails, including git being missing, exit non-zero with a message giving the version, commit and URL, and saying that network access to github.com is needed.
- The existing brew and apt branches exit early, so make sure bats is still installed when `shellcheck` or `jq` is also missing.

**`test/run-all.sh`:** after running `install-deps.sh`, source the version file and put `$PINNED_BATS_DIR/bin` first on `PATH`. If the directory doesn't exist, the system's bats is already the right version.

**`test/bats/install-deps.bats`:** these tests must never download anything. Use a stub `git`, and set `HOME` and `XDG_CACHE_HOME` to directories under `$BATS_TEST_TMPDIR`. The tests run with only the mocks directory on `PATH`, so link the real `dirname`, `mkdir`, `mktemp`, `mv` and `rm` into it as needed. Keep every existing test. Where a test expects bats to come from brew or apt, change it to check the new behaviour just as strictly:

- "Nothing missing" also checks that git wasn't called. Its bats stub must print `Bats 1.13.0`, taken from the version file.
- The brew and apt tests check that `shellcheck` and `jq` are still installed in one call, and that neither `bats` nor `bats-core` is passed to the package manager.
- The non-root and "neither available" tests still check for a non-zero exit that names the missing tools. The one where only bats was missing now uses `shellcheck` as the missing tool.

Add tests for the cases in the acceptance criteria.

### Acceptance Criteria
- `make test` passes and prints `Bats 1.13.0`, both with no bats installed and with 1.10.0 installed by apt
- A second `make test` downloads nothing
- Tests cover: installing when bats is missing; installing when another version is on `PATH`; no git call when the cached copy exists; no git call when the system's bats is already the fixed version; installing as non-root
- Tests cover a failed fetch and a `HEAD` that differs from the expected commit: both exit non-zero, name the version and commit, and leave neither `PINNED_BATS_DIR` nor a temporary directory behind
- The version and commit appear only in `test/bats-version.sh` among the scripts and tests
- No test is removed or skipped, and no test downloads anything
- `git status` shows no new untracked files after `make test`

## Stage 2: Use it in CI and simplify the docs

### Description

**`.github/workflows/ci.yml`:** remove `bats` from the `apt-get install` line. `make test` installs it through `test/install-deps.sh`. Keep `shellcheck` and `jq` there, because CI isn't root.

**`docs/setup/cloud-session-tests.md`:**

- Replace the "bats versions" section (the table and the "run it again with CI's version" steps) with a short section on the fixed version:
  - where it is set and where it is installed
  - how to change it: update the version and commit in `test/bats-version.sh`, then run `make test`. Get the commit with `git ls-remote https://github.com/bats-core/bats-core 'refs/tags/v<version>^{}'`. The `^{}` matters: without it, the command returns the tag object's ID instead of the commit.
  - how to run one file: `source test/bats-version.sh && PATH="$PINNED_BATS_DIR/bin:$PATH" bats test/bats/<file>.bats`
- Keep the advice about tests that start bats from inside bats; it still applies.
- Update the other mentions: the tools list, the `apt-get` commands (including the optional setup script), the network hosts (add `github.com`) and the timing table.

**`CLAUDE.md`:** in Testing, replace the paragraph about CI having a newer bats with one sentence that says the version is fixed in `test/bats-version.sh` and links to the section above.

**`docs/GETTING_AROUND.md`:** add `bats-version.sh` to the `test/` tree and correct the `install-deps.sh` description.

### Acceptance Criteria
- `ci.yml` no longer installs bats with `apt-get`
- No doc tells the reader to run the tests a second time with another bats version, and links to the changed section still work
- The docs explain how to change the version and how to run a single bats file
- `make test` passes

## Check before merging

CI skips draft PRs, so its result only appears once the epic PR is marked ready. Before merging, confirm that the CI log and a `make test` run in a new cloud session both print `Bats 1.13.0`.
