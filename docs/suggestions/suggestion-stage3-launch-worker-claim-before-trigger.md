The `launch_worker` step in `majordomo.py` claims the stage before triggering Jenkins. If the trigger fails (non-zero exit), the claim is released so the next run retries. If the trigger times out, the claim is kept — the worker may already be running, and the 12-hour sweep releases it. This distinction matters: a timeout is not the same as a failure.

Target: `docs/WORKFLOWS.md` or `docs/agent-workflow-spec.md` — add a note under worker launch describing the claim lifecycle and the timeout-vs-failure distinction.
