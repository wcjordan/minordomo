Stalled session logic lives in `publish-cloud-stages.py`, not in a separate script.

The stalled session check (Stage 6) was implemented inside `publish-cloud-stages.py` as
`_check_stalled_session()` rather than as a separate shared script. This keeps the GitHub
reads (labels, timeline, all session records) in one place and avoids a second network
round-trip per epic.

If future work needs to test the stalled logic in isolation, consider extracting it to
`shared/check-stalled-session.py`.

Target document: `docs/GETTING_AROUND.md` — update the entry for `publish-cloud-stages.py`
to mention that it also handles the stalled-session decision.
