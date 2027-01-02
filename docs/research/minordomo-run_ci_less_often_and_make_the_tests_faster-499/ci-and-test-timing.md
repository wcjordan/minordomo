# CI triggers and test timing

Measured on `dacd698` in a 4-CPU cloud session, as root, with bats 1.10.0.

## Timing

| What | Time | Tests |
|---|---|---|
| `make test` today (everything, bats files in sequence) | 3 min 45 s | 713 |
| bats only, 4 files at a time, `majordomo.bats` split in four | 60 s | 713 |
| Same, as the `nobody` user | 55 s | 713 |

All runs passed. The prototype started the largest files first (`ls -S`). Each file's own time in the parallel run:

| File | Seconds | Tests |
|---|---|---|
| majordomo, lines 429-928 (publish, ingestion, planning, dry run, errors, log file) | 26 | 21 |
| publish-cloud-stages | 22 | 25 |
| majordomo, lines 1406-end (close, completion, dry run, real scripts) | 21 | 14 |
| majordomo, lines 929-1405 (create_impl_tasks, launch_worker) | 18 | 14 |
| publish-stage | 15 | 22 |
| handle-worker-exit | 13 | 26 |
| majordomo, lines 156-428 (config, schedule, usage) | 6 | 13 |

The times add up to 226 s, so 4 CPUs can't do better than about 57 s. Splitting any further wouldn't help.

## Parallel safety

- The only fixed port is 18999, and only `check-usage.bats` uses it. Its tests must stay in sequence.
- No test writes to a fixed path in `/tmp` or to the checkout.
- `make check-safety` rewrites `shared/agent-settings.json` and `shared/pre-bash-guard.sh` in place. `test/run-all.sh` runs it before bats; it must not overlap with bats, which reads both files.

## Runner behaviour

- bats exits 1 for a failing test, a syntax error and an empty file.
- `xargs -P` exits 123 if any command it ran failed.
- `xargs -P` mixes output from different files, so each file's output has to be captured.
- The Jenkins image (`python:3.13-slim`) has bats but not GNU `parallel`.
- macOS has no `nproc`; `getconf _NPROCESSORS_ONLN` works on both.

## CI triggers

- Epic PRs are opened as drafts by `ensure-epic-pr.sh`. `run-finalizer.py` runs `remove-planning-docs.sh` (push) and then `finalize-epic-pr.sh` (`gh pr ready`). GitHub therefore gets a draft `synchronize` event and, seconds later, `ready_for_review`.
- Workflow-level concurrency applies even if the only job is then skipped. If the draft run started late, it could cancel the `ready_for_review` run, and the final commit would never be tested. Putting the draft flag in the concurrency group prevents this.
- For `pull_request`, `paths-ignore` is compared with the PR's whole diff, not the last push. A PR that has both code and planning docs still runs.
- A job skipped by `if:` counts as passed for required checks. A workflow skipped by a path filter stays pending, and would block merging if the check were required.
- Plan PRs that also add a `docs/suggestions/` file still run CI, since the issue only lists the planning and research folders.
- `main` has no required checks, and nothing in the pipeline reads CI results.
