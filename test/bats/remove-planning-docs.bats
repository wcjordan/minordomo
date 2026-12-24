#!/usr/bin/env bats
# Tests for shared/remove-planning-docs.sh

setup() {
    SCRIPT="$BATS_TEST_DIRNAME/../../shared/remove-planning-docs.sh"
    export GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T GIT_AUTHOR_EMAIL=t@t.com GIT_COMMITTER_EMAIL=t@t.com
    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    CLONE="$BATS_TEST_TMPDIR/clone"
    git init -q --bare "$REMOTE"
    git clone -q "$REMOTE" "$CLONE" 2>/dev/null
    git -C "$CLONE" checkout -q -b feature/x-1
    mkdir -p "$CLONE/docs/planning" "$CLONE/docs/research/x-1"
    echo a > "$CLONE/docs/planning/x-1-spec.md"
    echo a > "$CLONE/docs/planning/x-2-spec.md"
    echo a > "$CLONE/docs/research/x-1/notes.md"
    git -C "$CLONE" add . && git -C "$CLONE" commit -q -m init
}

@test "removes only this epic's docs and pushes; re-running is a no-op" {
    run "$SCRIPT" "$CLONE" x-1
    [ "$status" -eq 0 ]
    [ "$(git -C "$REMOTE" ls-tree -r --name-only feature/x-1)" = "docs/planning/x-2-spec.md" ]
    local sha; sha=$(git -C "$REMOTE" rev-parse feature/x-1)
    run "$SCRIPT" "$CLONE" x-1
    [ "$status" -eq 0 ]
    [ "$(git -C "$REMOTE" rev-parse feature/x-1)" = "$sha" ]
}

@test "wrong branch checked out: refuses" {
    git -C "$CLONE" checkout -q -b other
    run "$SCRIPT" "$CLONE" x-1
    [ "$status" -eq 1 ]
}
