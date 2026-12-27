# Future Work

Planned capabilities not yet implemented. File a GH Issue for any of these to have the system plan and implement it autonomously.

---

- **GH Actions migration** — when ready, Jenkinsfile logic moves to workflow YAML; Majordomo, planning agent, worker, and sweep job code remain unchanged
- **Parallel workers** — Majordomo launches N workers; Jenkins parallel builds; needs an atomic claim, since `gh-claim-stage.sh` is check-then-set
- **WIP commits** — if task failure rates or durations warrant it, introduce WIP commits mid-stage to reduce lost work on Jenkins crash
