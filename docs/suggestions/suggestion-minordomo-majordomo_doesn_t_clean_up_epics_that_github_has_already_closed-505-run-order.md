Correct where `publish_cloud_stages` runs in the two lists of Majordomo's steps.

`shared/majordomo.py` runs `requeue-planning.sh`, then `publish_cloud_stages`, then `advance-finished-epics.sh`. All three
run even when Claude usage is over the limit. The docs list publishing later, after stage checklists are created, which
wrongly implies it is skipped when over the limit.

Target documents:

- `docs/WORKFLOWS.md`, "When Majordomo Runs": move item 7 into item 3. The list also has two items numbered 9. Item 2
  says "both maintenance scripts"; there are now three maintenance steps.
- `docs/agent-workflow-spec.md`, "Majordomo Run Sequence": move item 8 into item 4.
