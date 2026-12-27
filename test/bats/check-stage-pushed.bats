#!/usr/bin/env bats
# Tests for shared/check-stage-pushed.sh

bats_require_minimum_version 1.5.0

SCRIPT=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/check-stage-pushed.sh"

    local mocks="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$mocks"

    # gh mock: returns commit messages from the COMMIT_MESSAGES env var, or 404.
    # Handles --jq '.[].commit.message' by printing each message on its own line.
    cat > "$mocks/gh" <<'MOCK'
#!/usr/bin/env bash
if [[ "${GH_404:-}" == "1" ]]; then
    echo "404" >&2; exit 1
fi
# If --jq is passed, output each commit message directly (one per line, like real gh).
python3 -c "
import os, sys
msgs = os.environ.get('COMMIT_MESSAGES', '').strip()
args = sys.argv[1:]
if '--jq' in args:
    # Print each message directly, separated by blank lines (gh outputs multi-line messages as-is)
    print(msgs) if msgs else None
else:
    import json
    lines = msgs.splitlines() if msgs else []
    print(json.dumps([{'commit': {'message': m}} for m in lines if m]))
" -- "$@"
MOCK
    chmod +x "$mocks/gh"
    export PATH="$mocks:$PATH"
}

@test "exits 0 when Beads-Task trailer matches (old form)" {
    export COMMIT_MESSAGES="Implement something

Beads-Task: minordomo-100.1"
    run "$SCRIPT" minordomo minordomo-100 minordomo-100.1
    [ "$status" -eq 0 ]
}

@test "exits 1 when Beads-Task trailer does not match" {
    export COMMIT_MESSAGES="Implement something

Beads-Task: minordomo-100.2"
    run "$SCRIPT" minordomo minordomo-100 minordomo-100.1
    [ "$status" -eq 1 ]
}

@test "exits 0 when Epic-Stage trailer matches (new form with stage number)" {
    export COMMIT_MESSAGES="Implement something

Epic-Stage: minordomo-replace_beads-436/3"
    run "$SCRIPT" minordomo minordomo-replace_beads-436 3
    [ "$status" -eq 0 ]
}

@test "exits 1 when Epic-Stage trailer does not match stage number" {
    export COMMIT_MESSAGES="Implement something

Epic-Stage: minordomo-replace_beads-436/2"
    run "$SCRIPT" minordomo minordomo-replace_beads-436 3
    [ "$status" -eq 1 ]
}

@test "exits 0 when Epic-Stage trailer is present and arg3 is a beads id (both formats checked)" {
    # The script checks both trailer formats; Epic-Stage: epic_key/arg3 is tried for any arg3.
    # When arg3 = "minordomo-100.1", Epic-Stage: minordomo-100/minordomo-100.1 won't match anything real,
    # but Beads-Task: minordomo-100.1 should.
    export COMMIT_MESSAGES="Implement something

Beads-Task: minordomo-100.1"
    run "$SCRIPT" minordomo minordomo-100 minordomo-100.1
    [ "$status" -eq 0 ]
}

@test "exits 1 when feature branch does not exist (404)" {
    export GH_404=1
    run "$SCRIPT" minordomo minordomo-100 minordomo-100.1
    [ "$status" -eq 1 ]
}

@test "exits 2 when wrong number of args" {
    run "$SCRIPT" minordomo minordomo-100
    [ "$status" -eq 2 ]
}
