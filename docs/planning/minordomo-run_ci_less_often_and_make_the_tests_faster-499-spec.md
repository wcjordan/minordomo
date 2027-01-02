# Run CI less often and make the tests faster

GitHub issue: #499

Stop CI runs whose result isn't useful, and run the bats files in parallel. Measurements and background are in `docs/research/minordomo-run_ci_less_often_and_make_the_tests_faster-499/ci-and-test-timing.md`.

## Decisions

- **Draft PRs are skipped with a job-level `if:`**, which would still count as passed if CI became a required check.
- **The concurrency group includes the draft flag.** Otherwise a late run for the finalizer's last push, made while the PR is still a draft, could cancel the run started by marking it ready.
- **The runner uses `xargs -P`**, because the Jenkins image doesn't have GNU `parallel`. Nothing is added to the image or to `test/install-deps.sh`.
- **Only whole files run in parallel.** Tests within a file stay in sequence.
- **`majordomo.bats` is split into four files.** In a prototype this brought the bats run to 60 s on 4 CPUs, close to the limit of about 57 s, so no other file needs splitting.

## Rules for every stage

- Don't remove, skip or weaken a test. There are 713 today (`bats --count test/bats/`). `launch-cloud-worker.bats` already has one `skip`; leave it in place.
- CI now only runs at the end of an epic, and not as root. Don't use `chmod` to cause a failure in a test, because root ignores file permissions.
- Update the docs listed in each stage in the same commit.

## Stage 1: Skip CI runs that aren't useful

### Description

Change `.github/workflows/ci.yml`. Leave the job's steps as they are.

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
    paths-ignore:
      - 'docs/planning/**'
      - 'docs/research/**'

concurrency:
  group: ci-${{ github.event.pull_request.number }}-${{ github.event.pull_request.draft }}
  cancel-in-progress: true

jobs:
  test:
    if: ${{ !github.event.pull_request.draft }}
```

Add short comments to the workflow saying:

- why the draft flag is in the concurrency group (see Decisions)
- that a PR skipped by `paths-ignore` could not be merged if this check became required

Add `test/bats/ci-workflow.bats`, which loads the workflow with PyYAML and checks the event types, ignored paths, concurrency settings and draft condition. PyYAML reads the key `on` as `True`.

Update the `ci.yml` line in `docs/GETTING_AROUND.md`, and add a sentence to `docs/WORKFLOWS.md` on when CI runs for plan PRs and epic PRs.

The real behaviour can only be seen on GitHub. This epic's own PR shows most of it: stage 2 and 3 pushes should show a skipped job, and marking the PR ready should run the tests. Don't open test PRs for this. List in the commit message what the reviewer should check on the PR before merging.

### Acceptance Criteria

- The workflow runs on `opened`, `synchronize`, `reopened` and `ready_for_review`, and the `test` job is skipped for draft PRs
- A PR that only changes `docs/planning/` or `docs/research/` doesn't start the workflow
- A newer push to a PR that is ready for review cancels the older run, and a run for a draft can't cancel a run for a ready PR
- `test/bats/ci-workflow.bats` covers these settings
- The docs say when CI runs
- `make test` passes

## Stage 2: Run the bats files in parallel

### Description

Add `test/run-bats.sh`, and call it from the bats section of `test/run-all.sh` in place of `bats test/bats/`.

- **Usage:** `bash test/run-bats.sh [dir]`, with `test/bats` as the default directory.
- **Parallel files:** run each `*.bats` file with its own `bats` process through `xargs -P`. Use one process per CPU, from `getconf _NPROCESSORS_ONLN`. Let `BATS_JOBS` override the number. Reject a value that isn't a positive whole number.
- **Order:** start the largest files first, so that a slow file doesn't start last.
- **Output:** save each file's output to a temporary directory that is removed on exit. When a file finishes, print one line with its name, result and time. Print the full output of each failed file once everything has finished, followed by a list of the failed files, so that failures are at the end of the log.
- **Total:** print the number of files and tests run.
- **Exit code:** non-zero if any file fails, if a file leaves no result (for example because its process was killed), or if the directory has no `.bats` files. One failure must not stop the other files from running.

Keep it compatible with bash 3.2 (the macOS version). `make check-safety` must still finish before bats starts, because it rewrites files that the tests read.

Add `test/run-bats.sh` to `test/shellcheck.sh`, and add `test/bats/run-bats.bats`. Its tests run the script on small fixture directories created in `$BATS_TEST_TMPDIR`. Running bats inside bats may need the outer run's `BATS_*` variables to be unset.

Measure `make test` before and after on the same machine. Add both times to a `## Results` section at the end of this spec and to the commit message. The finalizer reads this spec when it writes the PR description, so they end up in the PR.

Update:

- `docs/GETTING_AROUND.md`: list the new script
- `CLAUDE.md`, Testing section: files run in parallel, so a test must not share a fixed port or path with another file or write to the checkout; also mention `BATS_JOBS`
- `docs/setup/cloud-session-tests.md`: the measured time and test count. Keep the 10-minute timeout advice.

### Acceptance Criteria

- `make test` runs the bats files in parallel, up to one per CPU, without GNU `parallel`
- Tests cover: all files passing; one failing test, with the other files still running and the failure shown at the end; a file with a syntax error; an empty directory; an invalid `BATS_JOBS`
- `make test` exits non-zero if any bats file fails
- At least 713 tests run, plus those added by this epic, and the total printed matches `bats --count test/bats/`
- The before and after times are in the Results section and the commit message
- `make test` passes

## Stage 3: Split majordomo.bats

### Description

Split `test/bats/majordomo.bats` by its existing section headings. Move the tests without changing them.

| New file | Sections | Tests |
|---|---|---|
| `majordomo-checks.bats` | Config validation, schedule check, usage check | 13 |
| `majordomo-planning.bats` | publish_cloud_stages, issue ingestion, planning task evaluation, dry run, error reporting, log file and check-run-errors.py | 21 |
| `majordomo-implementation.bats` | create_impl_tasks, launch_worker | 14 |
| `majordomo-completion.bats` | close_completed_epics, check_story_completion, dry run (Stage 3 steps), real scripts | 14 |

Put the `load fake-gh` line, shared variables, `setup()` and helper functions in `test/bats/majordomo-helpers.bash`, and load it from each file with `load majordomo-helpers`. Delete `majordomo.bats`.

The `skip` message in `launch-cloud-worker.bats` refers to `majordomo.bats`. Change the filename in it to `majordomo-implementation.bats`.

Also run the four files as a non-root user, as CI does. In a cloud session, copy the repo to a temporary directory owned by `nobody` and use `runuser -u nobody` with `HOME` and `TMPDIR` set to writable directories. If `runuser` isn't available, say so in the commit message.

Measure `make test` again. Add the time to the Results section and the commit message, and update `docs/setup/cloud-session-tests.md`.

### Acceptance Criteria

- The names of the tests in the four files are the same as those in the old `majordomo.bats`: 62 in total, with none missing or repeated
- The test bodies are unchanged, and the shared setup is only in `majordomo-helpers.bash`
- `bats --count test/bats/` is the same before and after this stage
- The four files pass as root and as a non-root user
- The final time of `make test` is in the Results section and the commit message, and is lower than after stage 2 on the same machine
- `make test` passes

## Results

Time of `make test`, one run each, measured in the same 4-CPU cloud session, as root:

| When | Time | bats tests |
|---|---|---|
| Before (bats files in sequence) | 4 min 24 s, including installing shellcheck and bats | 713 |
| After stage 2 (bats files in parallel) | 1 min 29 s | 727 |
| After stage 3 (`majordomo.bats` split in four) | 1 min 15 s | 727 |
