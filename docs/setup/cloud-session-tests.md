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
- `bats` 1.10.0

`test/install-deps.sh` detects the missing commands and runs `apt-get update && apt-get install -y shellcheck bats`. On subsequent runs in the same session the tools are already present and nothing is installed.

---

## Environment

The **Default** environment works with no setup script and no environment variables. No repo-specific configuration is needed.

---

## Network hosts

`apt-get` fetches packages from:

- `archive.ubuntu.com`
- `security.ubuntu.com`
- `download.docker.com`

All three are on the default allowlist in the cloud environment. No other external hosts are needed once the tools are installed.

---

## Time

| Step | Time (measured) |
|---|---|
| `apt-get update && apt-get install -y shellcheck bats` | ~7 s |
| `make test` (727 bats tests, 9 sections, 4 CPUs) | ~1 min 15 s |

The bats files run in parallel, one per CPU, so the time depends on the machine. The total is close to the Bash tool's 2-minute default timeout, so ask for a 10-minute timeout when running `make test`:

```
Run `make test` with a 10-minute timeout.
```

---

## Limits

Nothing was found that can't run in a cloud session. The tests use mocks and a local server on `127.0.0.1:18999`; no external host is needed beyond the apt sources above.

---

## Optional setup script

If you want the tools cached across sessions, add this as the environment's setup script:

```bash
apt-get update && apt-get install -y shellcheck bats
```

**Warning:** if the setup script exits non-zero, the session may fail to start. Test the script before saving it. Installing from `test/install-deps.sh` instead adds about 7 seconds per new session and works in every environment without a setup script.

---

## Check before merging

A Jenkins worker cannot do this check. Do it **before merging the epic PR**, because Majordomo closes the issue after the merge.

1. Start a new cloud session with only `minordomo` selected, using the Default environment.
2. Ask it to check out the feature branch, run `make test` with a 10-minute timeout and no other setup, and comment on the tracking issue with: the result (pass/fail), the time taken, and anything that could not run.
3. Merge if it passes.

What has been measured (the figures above) is from a single planning session on an earlier commit. The second-session check — running the full test suite on the feature branch, with tools installed by `test/install-deps.sh` rather than by hand — still has to be done before merge.
