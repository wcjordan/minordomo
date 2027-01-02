# Shared setup and helpers for the majordomo-*.bats files (tests for shared/majordomo.py).
# Usage: `load majordomo-helpers`.

load fake-gh

SCRIPT=""
LOG_FILE=""
CONFIG_FILE=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    SCRIPT="$REPO_ROOT/shared/majordomo.py"
    MOCKS="$BATS_TEST_TMPDIR/mocks"
    LOG_FILE="$BATS_TEST_TMPDIR/run.log"
    CONFIG_FILE="$BATS_TEST_TMPDIR/config.yaml"

    # Minimal config for tests (single repo: chalk)
    cat > "$CONFIG_FILE" <<'EOF'
allowed_gh_users:
  - wcjordan
projects:
  - repo: chalk
base_branch: main
EOF

    # Default fake-gh state: no issues, no labels
    setup_fake_gh '{"chalk":{"issues":{},"labels":[],"pulls":[]}}'

    mkdir -p "$MOCKS"
    export PATH="$MOCKS:$PATH"

    # Default mock: schedule says proceed
    cat > "$MOCKS/check-schedule.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"schedule_check","status":"ok","action":"proceed"}))
sys.exit(0)
EOF

    # Default mock: usage says proceed
    cat > "$MOCKS/check-usage.py" <<'EOF'
#!/usr/bin/env python3
import json, sys
print(json.dumps({"step":"usage_check","status":"ok","action":"proceed"}))
sys.exit(0)
EOF

    # Default mock: requeue-planning.sh succeeds silently
    cat > "$MOCKS/requeue-planning.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: advance-finished-epics.sh succeeds silently
    cat > "$MOCKS/advance-finished-epics.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: gh-list-impl-ready.sh returns no epics
    cat > "$MOCKS/gh-list-impl-ready.sh" <<'EOF'
#!/usr/bin/env bash
echo '[]'
EOF

    # Default mock: claude-trigger.sh returns a session URL
    cat > "$MOCKS/claude-trigger.sh" <<'EOF'
#!/usr/bin/env bash
echo "https://claude.ai/session/test-123"
EOF

    # Default mock: plan-pr-state.sh returns "none" (no plan PR)
    cat > "$MOCKS/plan-pr-state.sh" <<'EOF'
#!/usr/bin/env bash
echo "none"
EOF

    # Default mock: jenkins-trigger.sh succeeds
    cat > "$MOCKS/jenkins-trigger.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: publish-cloud-stages.py succeeds (no-op: no cloud claims in default state)
    PUBLISH_CLOUD_CALLS="$BATS_TEST_TMPDIR/publish-cloud-calls.txt"
    touch "$PUBLISH_CLOUD_CALLS"
    cat > "$MOCKS/publish-cloud-stages.py" <<EOF
#!/usr/bin/env python3
import sys
with open("$PUBLISH_CLOUD_CALLS", "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\n")
sys.exit(0)
EOF

    # Default mock: ensure-feature-branch.sh succeeds
    cat > "$MOCKS/ensure-feature-branch.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    # Default mock: delete-epic-branches.sh succeeds
    cat > "$MOCKS/delete-epic-branches.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF

    chmod +x "$MOCKS"/*

    # Required env vars for scripts that check them
    export GH_TOKEN="${GH_TOKEN:-test-token}"
    export ROOT_DOMAIN="${ROOT_DOMAIN:-minordomo.example.com}"
}

run_majordomo() {
    run python3 "$SCRIPT" --config "$CONFIG_FILE" --log-file "$LOG_FILE" "$@"
    echo "$output"
}

parse_log() {
    # Parse last JSON object from output (the run log)
    echo "$output" | python3 -c "
import sys, json
lines = sys.stdin.read().strip().splitlines()
for line in reversed(lines):
    line = line.strip()
    if line.startswith('{'):
        print(line)
        break
"
}

log_jq() {
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(json.dumps(d$([ -n "$1" ] && echo "['$1']" || echo ""), indent=2))
" 2>/dev/null || parse_log
}

get_field() {
    parse_log | python3 -c "import sys,json; d=json.load(sys.stdin); print(d.get('$1',''))"
}

get_step_field() {
    local step="$1" field="$2"
    parse_log | python3 -c "
import sys, json
d = json.load(sys.stdin)
for s in d.get('steps', []):
    if s.get('step') == '$step':
        print(s.get('$field', ''))
        break
"
}
