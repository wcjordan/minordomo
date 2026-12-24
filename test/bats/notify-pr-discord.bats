#!/usr/bin/env bats
# Tests for shared/notify-pr-discord.js

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export REPO_ROOT
    SCRIPT="$REPO_ROOT/shared/notify-pr-discord.js"
    DISCORD_SEND_STUB="$REPO_ROOT/test/fixtures/discord-send-stub.js"
    export SCRIPT DISCORD_SEND_STUB
}

@test "sends Discord message for pr_url in steps" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
```json
{
  "status": "success",
  "steps": [
    {"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/1"}
  ],
  "errors": []
}
```
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    grep -qF "New PR opened: https://github.com/example/repo/pull/1" "$TMPOUT"
    rm -f "$TMPOUT"
}

@test "sends Discord messages for pr_urls array in steps" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
```json
{
  "status": "success",
  "steps": [
    {"step": "check_story_completion", "status": "ok", "pr_urls": ["https://github.com/example/repo/pull/2", "https://github.com/example/repo/pull/3"]}
  ],
  "errors": []
}
```
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    grep -qF "New PR opened: https://github.com/example/repo/pull/2" "$TMPOUT"
    grep -qF "New PR opened: https://github.com/example/repo/pull/3" "$TMPOUT"
    rm -f "$TMPOUT"
}

@test "exits 0 with no messages when no PR URLs in run log" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
```json
{
  "status": "success",
  "steps": [
    {"step": "load_config", "status": "ok"}
  ],
  "errors": []
}
```
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    [ ! -s "$TMPOUT" ]
    rm -f "$TMPOUT"
}

@test "exits 0 with warning when DISCORD_WEBHOOK_URL is unset" {
    TMPLOG="$(mktemp)"
    echo '{"status":"success","steps":[],"errors":[]}' > "$TMPLOG"
    run env -u DISCORD_WEBHOOK_URL DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "not set"
}

@test "exits 0 with warning when DISCORD_WEBHOOK_URL is empty" {
    TMPLOG="$(mktemp)"
    echo '{"status":"success","steps":[],"errors":[]}' > "$TMPLOG"
    run env DISCORD_WEBHOOK_URL="" DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "empty"
}

@test "exits 0 with warning when DISCORD_WEBHOOK_URL is not a Discord webhook URL" {
    TMPLOG="$(mktemp)"
    echo '{"status":"success","steps":[],"errors":[]}' > "$TMPLOG"
    run env DISCORD_WEBHOOK_URL="https://example.com/not-a-discord-url" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "does not look like a Discord webhook URL"
}

@test "exits 0 with warning when run-log file is missing" {
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        node "$SCRIPT" "/nonexistent/path/to/prompt-output.txt"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "WARNING"
}

@test "sends Discord messages for PR URLs from every run log in a multi-stage output" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
=== Agent Output ===
Stage 1 done.
```json
{"status": "success", "steps": [{"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/65"}], "errors": []}
```

=== Token Usage ===
  Input tokens:      100

=== Agent Output ===
```json
{"status": "success", "steps": [{"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/66"}], "errors": []}
```

=== Agent Output ===
{"status": "success", "steps": [{"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/67"}], "errors": []}
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    grep -qF "New PR opened: https://github.com/example/repo/pull/65" "$TMPOUT"
    grep -qF "New PR opened: https://github.com/example/repo/pull/66" "$TMPOUT"
    grep -qF "New PR opened: https://github.com/example/repo/pull/67" "$TMPOUT"
    rm -f "$TMPOUT"
}

@test "finds pr_urls in a later JSON block when an earlier block is not the run log" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
Skip details:
```json
{"skip_details": [{"epic_key": "x-1", "reason": "pr_not_yet_merged"}]}
```
Run log:
```json
{"status": "success", "steps": [{"step": "check_story_completion", "status": "ok", "pr_urls": ["https://github.com/example/repo/pull/68"]}], "errors": []}
```
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    grep -qF "New PR opened: https://github.com/example/repo/pull/68" "$TMPOUT"
    rm -f "$TMPOUT"
}

@test "sends one message per PR URL when the same URL appears twice" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    cat > "$TMPLOG" <<'BATSEOF'
```json
{"status": "success", "steps": [{"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/9"}], "errors": []}
```
{"status": "success", "steps": [{"step": "open_pr", "status": "ok", "pr_url": "https://github.com/example/repo/pull/9"}], "errors": []}
BATSEOF
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    [ "$(grep -cF "pull/9" "$TMPOUT")" -eq 1 ]
    rm -f "$TMPOUT"
}

@test "announces ready_pr_urls as ready for review" {
    TMPLOG="$(mktemp)"
    TMPOUT="$(mktemp)"
    echo '{"status": "success", "steps": [{"step": "check_story_completion", "pr_urls": [], "ready_pr_urls": ["https://github.com/example/repo/pull/70"]}], "errors": []}' > "$TMPLOG"
    run env DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/123/test-token" \
        DISCORD_SEND_SCRIPT="$DISCORD_SEND_STUB" \
        DISCORD_STUB_OUT="$TMPOUT" \
        node "$SCRIPT" "$TMPLOG"
    rm -f "$TMPLOG"
    [ "$status" -eq 0 ]
    grep -qF "PR ready for review: https://github.com/example/repo/pull/70" "$TMPOUT"
    ! grep -qF "New PR opened" "$TMPOUT"
    rm -f "$TMPOUT"
}
