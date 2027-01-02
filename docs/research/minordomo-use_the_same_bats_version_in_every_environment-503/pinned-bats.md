# Research: one bats version everywhere

Measured January 2027 in a cloud session, on `main` after #501 and #502 were merged.

## Current state

- `test/run-all.sh` (`make test`) runs `test/install-deps.sh` as a child process, so the installer can't change `PATH` for the later sections.
- `test/install-deps.sh` only checks that a `bats` command exists. It uses `brew` or `apt-get` (root only) and exits early in each branch.
- `test/run-bats.sh` runs whichever `bats` is first on `PATH`. A test in `test/bats/run-bats.bats` puts a mock `bats` first on `PATH`, so `run-bats.sh` must not put the pinned one in front itself.
- `.github/workflows/ci.yml` installs `shellcheck bats jq` with `sudo apt-get`, then runs `make test` as non-root.
- `minordomo-container-builder/Dockerfile` installs bats with apt. Other repos' Jenkins jobs use the same image. minordomo's own worker now runs in cloud sessions (`shared/config.yaml`).
- `test/shellcheck.sh` lists the test scripts it checks by name.

## Fetching bats

- The annotated tag `v1.13.0` points to commit `3bca150ec86275d6d9d5a4fd7d48ab8b6c6f3d87`. (`d6a46f2c...` is the tag object, not the commit.)
- `git fetch --depth 1 https://github.com/bats-core/bats-core <commit>` works from a cloud session, takes about 0.4 s and uses 2.6 MB.
- Fetching by commit doesn't involve the tag, so a moved tag has no effect. A remote without that commit fails with `not our ref`.
- A commit is safer than a checksum of GitHub's generated source archives, whose bytes aren't guaranteed to stay the same.
- bats runs directly from the checkout's `bin/bats`; its own `install.sh` isn't needed.

## Prototype results

A prototype (version file, fetch in `install-deps.sh`, `PATH` set in `run-all.sh`) was run in a copy of the repo:

- With no bats installed, `make test` printed `Bats 1.13.0` and ran 727 tests in 58 s. The only failures were 6 tests in `install-deps.bats`. They run with a `PATH` of stubs only, and expect bats to come from brew or apt, so they need updating for the new behaviour.
- A second run of `install-deps.sh` made no git calls.
- An unreachable URL, and a repo without the commit, were both refused with exit 1, and nothing was installed.

## Gotcha

bats sets `BATS_*` variables itself, and `run-bats.bats` clears them, so the new variables need another prefix (`PINNED_BATS_*`).
