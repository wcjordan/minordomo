# Open Design Questions

Questions that materially affect spec shape and cannot be settled from the codebase alone.

## Q1: Epic key format

The Story bead ID (e.g. `minordomo-ofr`) appears in branch names, spec/research paths, commit
trailers, and scripts. What replaces it?

**Options:**
- `<repo>-<issue-number>` (e.g. `minordomo-436`) — numeric, derivable from issue URL, no manual
  naming; works for all branch-name and path contexts; potential confusion with current bead-style IDs
- Keep human-readable slug, generated from issue title on ingestion (e.g. `minordomo-replace-beads`)
  — readable but requires a slug-generation step and collision handling
- Just the issue number per-repo (e.g. `436`) — simplest but requires the repo in every context
  that currently only holds the epic key

**Impact:** Every branch name, spec path, research path, commit trailer, and script that takes an
EPIC_KEY argument changes shape.

## Q2: Atomic claim mechanism

The issue body is not an atomic data structure. Beads' Dolt DB gave atomic `--claim`. Without it,
Majordomo could double-launch if two runs somehow overlap. `disableConcurrentBuilds()` prevents
concurrent Majordomo runs, but leaves a window between "check for in-progress" and "mark in-progress".

**Options:**

A. **Rely on disableConcurrentBuilds alone.** The gap between check and mark is within a single
   Majordomo run; no second run can start while it is in flight. Write: append `<!-- started: ts -->`
   to the matching checklist line. Read: scan the issue body for that marker. No external coordination
   needed. Stale detection uses the embedded timestamp.

B. **Use a git branch as a lock.** Creating `feature/<epic>-stage-N-lock` on GitHub is atomic
   (second creation fails). Majordomo tries to push this branch; success = claimed. Sweep deletes
   stale lock branches. More moving parts; requires a git push per stage claim.

C. **Use a dedicated "in-progress" label** (e.g. `stage-in-progress`). Not truly atomic, but
   combined with disableConcurrentBuilds the race window is negligible. Stale detection must use
   another source for the start time.

**Impact:** Which path is chosen determines whether a locking script, a dedicated label, or just
an HTML comment in the body carries the claim state and stale timestamp.

## Q3: Finish-first vs. migrate in-flight beads work

The issue says the pipeline must keep working at every stage of the implementation, and that this
epic itself runs under beads. Options:

A. **Finish-first.** All currently in-flight beads epics are completed before the final
   cutover stage runs. Stages 1–N-1 build and test the new GH-tracking infrastructure alongside
   beads without switching. Stage N makes the atomic swap: Majordomo reads GH, workers receive
   EPIC_KEY, and beads is deleted. Simple to reason about; requires that no new epics start near
   the cutover.

B. **Dual-mode.** The pipeline runs both tracking systems simultaneously for a window. Majordomo
   writes both beads and GH issue state. Workers can be driven by either. More complex, but allows
   migration without a freeze window.

**Impact:** Determines stage count, whether a freeze window is needed, and whether the cutover
stage is a flag-flip or a gradual migration.

## Q4: State label names

The issue says labels "covering at least: planning, plan awaiting review, implementing, and
awaiting final review." Proposed names (using a `state:` prefix for grouping):

- `state:planning`
- `state:plan-awaiting-review`
- `state:implementing`
- `state:awaiting-final-review`

Or without prefix: `planning`, `plan-awaiting-review`, `implementing`, `awaiting-final-review`.

Also: replace `beads-ingested` with what? (`pipeline-ingested`? `gh-ingested`?)

**Impact:** These labels need to be created on each repo's GitHub label set, and all scripts that
set/check state depend on the exact strings.

## Q5: Trust boundary for issue body edits

The GH issue is public. Anyone can edit a public issue on a public repo (if they have
collaborator access) or submit edits in some other way. The pipeline must only act on
checklist/state values written by trusted actors (`allowed_gh_users`).

Proposed approach: before reading checklist state, check the issue's last-update actor via the
GitHub Events API (`GET /repos/{owner}/{repo}/issues/{number}/events`), and only trust the most
recent body-edit event from a login in `allowed_gh_users`. Discard state from untrusted edits.

This adds latency and an extra API call per check. Alternative: accept the risk (the pipeline is
internal, not adversarial) and skip the per-read trust check; instead, enforce trust only at
write time (the pipeline is the only writer).

**Impact:** Determines whether a trust-verification wrapper is needed around every issue-body read.
