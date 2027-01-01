# Cloud session test run (2027-01-01 UTC)

Measured in the planning session for #459: a new Claude Code cloud session with only `minordomo` selected, at commit `bfc7fc5`.

## Environment

- Ubuntu 24.04, running as root, 4 CPUs, 15 GB RAM
- Already installed: `jq` 1.7, Python 3.13 with PyYAML 6.0.3, Node 22, `gh`, `make`, `git`
- Missing: `shellcheck`, `bats`, `brew`
- Network access is limited: `example.com` was refused. The Ubuntu package hosts worked.

## Results

| Step | Result | Time |
|---|---|---|
| `bash test/run-all.sh`, nothing installed | Fails: `brew: command not found` (`test/run-all.sh:22`) | immediate |
| `apt-get install -y shellcheck bats`, no update first | Fails: `Unable to locate package` (package lists are empty) | immediate |
| `apt-get update` | Works | 3 s |
| `apt-get install -y shellcheck bats` | Works: shellcheck 0.9.0, bats 1.10.0 | 4 s |
| `make test` | **Passes: 9 sections passed, 0 failed; 518 bats tests passed** | **2 min 25 s** |

No test was skipped or changed, and nothing was found that can't run in a cloud session.

Not yet shown: a second, new session passing without manual installs. That needs the change to `run-all.sh`.

## Things to know

- Claude's Bash tool waits 2 minutes by default, and the tests take longer. The call was moved to the background and still finished. A call can ask for up to 10 minutes.
- `make test` leaves an untracked `shared/__pycache__/`; `.gitignore` only has `.env`.
- The apt sources are `archive.ubuntu.com`, `security.ubuntu.com` and `download.docker.com`. All are on the default allowlist in the cloud environment docs.
- The tests use mocks and a local server on `127.0.0.1:18999`. No external host was seen to be needed once the tools are installed.

## Parallel runs (not part of the plan)

| Command | Result | Time |
|---|---|---|
| `bats --jobs 4 test/bats/` | 517 of 518 passed | 1 min 27 s |
| `bats --jobs 4 --no-parallelize-within-files test/bats/` | 518 passed (one run) | 1 min 7 s |

The failure was in `check-usage.bats`, whose tests all bind port 18999. It is a clash between tests, not a cloud problem. `--jobs` needs GNU `parallel`, which apt installs with `bats` unless `--no-install-recommends` is used, as it is in the Jenkins image.

## Where setup can live

From https://code.claude.com/docs/en/cloud-environments:

- A setup script is saved in the environment's dialog, not the repo. It runs as root before Claude starts, and its result is cached for about two days.
- If it exits non-zero, the session can fail to start.
- The Default environment has no setup script.

Installing from `test/run-all.sh` instead is versioned, applies in every environment, and costs about 7 seconds per new session.

## Constraints on the implementation

- The Jenkins worker image already has both tools, so the install path won't run there.
- `shared/safety-rules.yaml` blocks `sudo` and `brew install` in agent commands. The script must not call `sudo`.
- CI installs the tools itself (`.github/workflows/ci.yml`) and isn't root.
- `test/shellcheck.sh` only lints `shared/*.sh`.
- Majordomo closes an epic once its PR merges (`docs/WORKFLOWS.md`), so the second-session check has to happen before the merge.
