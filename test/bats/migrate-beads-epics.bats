#!/usr/bin/env bats
# Tests for shared/migrate-beads-epics.py

load fake-gh

# beads <children JSON> [repo] [issue extras JSON]
beads() {
    local repo="${2:-chalk}"
    setup_fake_gh "$(jq -n --argjson x "${3:-{\}}" '{chalk:{issues:{"5":({title:"T",body:"Text",labels:["beads-ingested"]}+$x)}}}')"
    export BD_CLOSED="$BATS_TEST_TMPDIR/closed" BD_CHILDREN="$1"
    : > "$BD_CLOSED"
    export BD_STORIES="[{\"id\":\"chalk-ab1\",\"title\":\"Story: X\",\"status\":\"open\",\"priority\":1,\"description\":\"GH Issue: https://github.com/wcjordan/$repo/issues/5\"}]"
    cat > "$MOCKS/bd" <<'MOCK'
#!/usr/bin/env bash
case "$1 $2" in
    "list --json") echo "$BD_STORIES" ;;
    "list --parent") echo "$BD_CHILDREN" ;;
    "close "*) echo "$2" >> "$BD_CLOSED" ;;
    "dolt "*) ;;
    *) echo "mock bd: unhandled: $*" >&2; exit 1 ;;
esac
MOCK
    chmod +x "$MOCKS/bd"
}
bead() { echo "{\"id\":\"chalk-ab1.$1\",\"title\":\"$2\",\"status\":\"$3\"}"; }
migrate() { run python3 "$REPO_ROOT/shared/migrate-beads-epics.py"; echo "$output"; }
labels() { gh_state '.chalk.issues["5"].labels | join(",")'; }
closed() { paste -sd, "$BD_CLOSED"; }

@test "open plan: planning, keeps key and priority, closes beads with the Story last" {
    beads "[$(bead 1 'Plan: X' open)]"; migrate
    [ "$status" -eq 0 ]
    [ "$(labels)" = "beads-ingested,epic-key:chalk-ab1,pipeline-ingested,P1,state:planning" ]
    [ "$(closed)" = "chalk-ab1.1,chalk-ab1" ]
    [ "$("$REPO_ROOT/shared/resolve-epic-key.sh" chalk 5)" = chalk-ab1 ]
}
@test "plan in progress: awaiting review" {
    beads "[$(bead 1 'Plan: X' in_progress)]"; migrate
    [[ "$(labels)" == *state:plan-awaiting-review ]]
}
@test "some stages done: implementing, with the finished stages ticked, in stage order" {
    beads "[$(bead 1 'Plan: X' closed),$(bead 3 'Stage 2: B' open),$(bead 2 'Stage 1: A' closed)]"; migrate
    [ "$status" -eq 0 ]
    [[ "$(labels)" == *state:implementing ]]
    [[ "$(gh_state '.chalk.issues["5"].body')" == Text*"- [x] Stage 1: A"*"- [ ] Stage 2: B" ]]
    [ "$(closed)" = "chalk-ab1.3,chalk-ab1" ]
}
@test "all stages done: awaiting final review" {
    beads "[$(bead 1 'Plan: X' closed),$(bead 2 'Stage 1: A' closed)]"; migrate
    [[ "$(labels)" == *state:awaiting-final-review ]]
}
@test "stage in progress, or repo not tracked: left in beads" {
    beads "[$(bead 2 'Stage 1: A' in_progress)]"; migrate
    [ "$status" -eq 0 ]; [ "$(labels)" = beads-ingested ]; [ -z "$(closed)" ]
    beads "[$(bead 1 'Plan: X' open)]" forester; migrate
    [ "$status" -eq 0 ]; [ -z "$(closed)" ]
}
@test "issue already closed, or already migrated: only closes the beads" {
    beads "[$(bead 2 'Stage 1: A' closed)]" chalk '{"state":"closed"}'; migrate
    [ "$(labels)" = beads-ingested ]; [ "$(closed)" = chalk-ab1 ]
    beads "[$(bead 1 'Plan: X' open)]" chalk '{"labels":["state:implementing"]}'; migrate
    [ "$(labels)" = state:implementing ]; [ "$(closed)" = "chalk-ab1.1,chalk-ab1" ]
}
@test "failure part way: beads stay open and a second run completes it" {
    beads "[$(bead 2 'Stage 1: A' closed),$(bead 3 'Stage 2: B' open)]"
    GH_FAIL=PATCH migrate
    [ "$status" -eq 1 ]; [ -z "$(closed)" ]; [[ "$(labels)" != *state:* ]]
    migrate
    [ "$status" -eq 0 ]; [[ "$(labels)" == *state:implementing ]]
    [ "$(gh_state '.chalk.issues["5"].body' | grep -c 'Implementation Stages')" -eq 1 ]
}
