# Test helper: `load fake-gh` then call setup_fake_gh '<state JSON>'. See test/fixtures/fake-gh.py.

setup_fake_gh() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$MOCKS"
    cp "$REPO_ROOT/test/fixtures/fake-gh.py" "$MOCKS/gh"
    export PATH="$MOCKS:$PATH" GH_STATE="$BATS_TEST_TMPDIR/gh-state.json" GH_CALLS="$BATS_TEST_TMPDIR/gh-calls.txt"
    : > "$GH_CALLS"
    echo "$1" > "$GH_STATE"
}

# Print the result of a jq filter over the fake's current state.
gh_state() { jq -r "$1" "$GH_STATE"; }

hours_ago() { python3 -c "
import sys
from datetime import datetime, timedelta, timezone
print((datetime.now(timezone.utc) - timedelta(hours=float(sys.argv[1]))).strftime('%Y-%m-%dT%H:%M:%SZ'))" "$1"; }
