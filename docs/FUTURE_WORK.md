# Future Work

Planned capabilities not yet implemented. File a GH Issue for any of these to have the system plan and implement it autonomously.

---

## Spec Evolution

**Goal:** Harden the worker with spec update handling so plan changes are captured and propagated.

### Spec Update Handling

If implementation of a stage reveals necessary changes to the plan:
- Worker updates the spec doc (`docs/planning/<EPIC_KEY>-spec.md`) in place
- Updated spec doc is included in the stage's commit on the feature branch
- The next stage starts from the updated feature branch tip, picking up the revised spec automatically
- Note: the spec doc is present on the feature branch throughout implementation and is deleted by Majordomo (Step 9) before the feature→main PR is marked ready — spec evolution happens before that point

This already works mechanically (workers start from the feature branch tip and read the spec); this work is about making it an explicit documented behavior with test coverage, and ensuring the worker's system prompt instructs it to do so.

### Acceptance Criteria

- Worker system prompt explicitly instructs the agent to update the spec doc when the plan changes during implementation
- The commit message notes when the spec was updated and summarizes what changed
- A test or dry-run validates the spec-update path

---

## Other Considerations

- **GH Actions migration** — when ready, Jenkinsfile logic moves to workflow YAML; Majordomo, planning agent, worker, and sweep job code remain unchanged
- **Parallel workers** — Majordomo launches N workers; Jenkins parallel builds; `beads-write.sh update --claim` is the atomic claim operation
- **WIP commits** — if task failure rates or durations warrant it, introduce WIP commits to task branch mid-task to reduce lost work on Jenkins crash
