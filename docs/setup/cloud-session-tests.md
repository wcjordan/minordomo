# Running the Tests in a Claude Code Cloud Session

This guide covers running `make test` in a Claude Code cloud session — what the environment provides, what the test suite installs, and how to verify the tests pass before merging.

---

## Tools

**Pre-installed** in the cloud environment (measured on Ubuntu 24.04):

- `jq` 1.7
- Python 3.13 with PyYAML 6.0.3
- Node 22
- `gh`, `make`, `git`

**Installed by `make test`** (via `test/install-deps.sh`):

- `shellcheck` 0.9.0
- `bats`, at the version set in `test/bats-version.sh` (see [The bats version](#the-bats-version))

`test/install-deps.sh` installs `shellcheck` with `apt-get update && apt-get install -y shellcheck`, and fetches bats from GitHub. On subsequent runs in the same session the tools are already present and nothing is installed.

---

## The bats version

`make test` uses the same bats version in every environment: cloud sessions, CI, Jenkins and macOS. `test/bats-version.sh` sets the version and its commit.

`test/install-deps.sh` fetches that commit into `~/.cache/minordomo/bats-<commit>` (or under `$XDG_CACHE_HOME`, if set) and checks it. It doesn't change a bats that is already installed on the system, and it downloads nothing if the right version is already there. If the download fails, `make test` stops.

**To change the version**, update the version and the commit in `test/bats-version.sh`, then run `make test`. Get the commit with:

```bash
git ls-remote https://github.com/bats-core/bats-core 'refs/tags/v<version>^{}'
```

Keep the `^{}`. Without it, the command returns the ID of the tag object instead of the commit.

**To run a single file**, after `make test` has run once on the machine:

```bash
source test/bats-version.sh && PATH="$PINNED_BATS_DIR/bin:$PATH" bats test/bats/<file>.bats
```

Take extra care with tests that start bats from inside bats. Use `run_script` in `test/bats/run-bats.bats` as an example: it clears the outer run's `BATS_*` variables and takes bats' internal directory off `PATH`.

---

## Environment

The **Default** environment works with no setup script and no environment variables. No repo-specific configuration is needed.

---

## Network hosts

`apt-get` fetches packages from:

- `archive.ubuntu.com`
- `security.ubuntu.com`
- `download.docker.com`

`git` fetches bats from `github.com`.

All four are on the default allowlist in the cloud environment. No other external hosts are needed once the tools are installed.

---

## Time

| Step | Time (measured) |
|---|---|
| `apt-get update && apt-get install -y shellcheck` | ~4 s |
| Fetching bats | ~1 s |
| `make test` (736 bats tests, 9 sections, 4 CPUs) | ~1 min 15 s |

The bats files run in parallel, one per CPU, so the time depends on the machine. The total is close to the Bash tool's 2-minute default timeout, so ask for a 10-minute timeout when running `make test`:

```
Run `make test` with a 10-minute timeout.
```

---

## Limits

Nothing was found that can't run in a cloud session. The tests use mocks and a local server on `127.0.0.1:18999`; no external host is needed beyond those listed above.

---

## Optional setup script

If you want the tools cached across sessions, add this as the environment's setup script:

```bash
apt-get update && apt-get install -y shellcheck
```

bats isn't included, because `make test` fetches its own version in about a second.

**Warning:** if the setup script exits non-zero, the session may fail to start. Test the script before saving it. Installing from `test/install-deps.sh` instead adds about 5 seconds per new session and works in every environment without a setup script.

---

## Check before merging

A Jenkins worker cannot do this check. Do it **before merging the epic PR**, because Majordomo closes the issue after the merge.

1. Start a new cloud session with only `minordomo` selected, using the Default environment.
2. Ask it to check out the feature branch, run `make test` with a 10-minute timeout and no other setup, and comment on the tracking issue with: the result (pass/fail), the time taken, and anything that could not run.
3. Merge if it passes.

What has been measured (the figures above) is from a single planning session on an earlier commit. The second-session check — running the full test suite on the feature branch, with tools installed by `test/install-deps.sh` rather than by hand — still has to be done before merge.
