#!/usr/bin/env bats
# Tests for shared/setup-workspace.sh
# Prereq: bats-core (brew install bats-core)
# Run from repo root: bats test/bats/setup-workspace.bats

REPO_ROOT=""
REMOTE=""

setup() {
    REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"

    # Create a local bare git repo to act as the GitHub remote.
    # Setting HEAD → bootstrap before the first clone ensures all subsequent
    # clones check out the bootstrap branch instead of landing in a detached/unborn state.
    REMOTE="$BATS_TEST_TMPDIR/remote.git"
    git init --bare "$REMOTE" -q
    git -C "$REMOTE" symbolic-ref HEAD refs/heads/bootstrap
    local init="$BATS_TEST_TMPDIR/init"
    git clone "$REMOTE" "$init" -q
    git -C "$init" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "Initial commit" -q
    git -C "$init" push origin HEAD:bootstrap -q

    # Work dir: a temp directory with shared/config.yaml so scripts find the config
    cd "$BATS_TEST_TMPDIR"
    mkdir -p shared
    cp "$REPO_ROOT/shared/config.yaml" shared/config.yaml

    # Mock binaries in a temp dir prepended to PATH
    local mocks="$BATS_TEST_TMPDIR/mocks"
    mkdir -p "$mocks"
    export REMOTE

    cat > "$mocks/gh" << 'MOCK'
#!/usr/bin/env bash
case "$1 $2" in
  "auth setup-git") exit 0 ;;
  "api /repos/wcjordan/minordomo/issues?labels=epic-key:minordomo-ofr&state=all")
    # Mock returns the jq-extracted number directly (--jq '.[0].number // empty')
    echo '436'
    ;;
  "repo clone")
    # gh repo clone wcjordan/REPO REPO  → args: $3=wcjordan/REPO $4=REPO
    git clone "$REMOTE" "$4" -q
    ;;
  "api /repos/wcjordan/minordomo/issues?labels=epic-key:"*)
    # Return empty string to simulate no matching issue (jq '.[0].number // empty' on [])
    ;;

  *) echo "mock gh: unhandled: $*" >&2; exit 1 ;;
esac
MOCK
    chmod +x "$mocks/gh"

    export PATH="$mocks:$PATH"

    # Required env vars
    export EPIC_KEY="minordomo-test_feature-1"
    export GH_TOKEN="fake-gh-token"
    export BASE_BRANCH="bootstrap"
    export ROOT_DOMAIN="test.example.com"
    export START_STAGE_NUM="2"
    unset REPO FEATURE_BRANCH
}

@test "worker mode: exports REPO, EPIC_KEY, FEATURE_BRANCH correctly" {
    # Pre-create feature branch on remote
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q

    source "$REPO_ROOT/shared/setup-workspace.sh"
    [ "$REPO" = "minordomo" ]
    [ "$EPIC_KEY" = "minordomo-test_feature-1" ]
    [ "$FEATURE_BRANCH" = "feature/minordomo-test_feature-1" ]
    [ "$GH_ISSUE_NUMBER" = "1" ]
    [ "$STAGE_NUM" = "2" ]
    [ "$AGENT_ROLE" = "worker" ]
    # SHARED must point to the infrastructure shared/, not the cloned repo's.
    [[ "$SHARED" == */shared ]] && [[ "$SHARED" != *"/minordomo/shared" ]]
}

@test "exports AGENT_ROLE as worker" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q

    source "$REPO_ROOT/shared/setup-workspace.sh"
    [ "$AGENT_ROLE" = "worker" ]
}

@test "worker mode: checks out the feature branch and stays on it" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q

    source "$REPO_ROOT/shared/setup-workspace.sh"
    [ "$(git branch --show-current)" = "feature/minordomo-test_feature-1" ]
    [ "$FEATURE_BRANCH" = "feature/minordomo-test_feature-1" ]
}

@test "first task triggers merge of base branch into feature branch" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q

    # Advance the base branch with a new commit after feature branch was created
    git -C "$work" checkout bootstrap -q
    git -C "$work" -c user.email="t@t.com" -c user.name="T" \
        commit --allow-empty -m "base branch advance" -q
    git -C "$work" push origin bootstrap -q

    # START_STAGE_NUM=1 → IS_FIRST_TASK=yes
    START_STAGE_NUM="1"
    source "$REPO_ROOT/shared/setup-workspace.sh"

    # Verify the feature branch on the remote now matches the bootstrap tip (merge was pushed)
    local bootstrap_sha after_sha
    bootstrap_sha=$(git ls-remote "$REMOTE" refs/heads/bootstrap | awk '{print $1}')
    after_sha=$(git ls-remote "$REMOTE" refs/heads/feature/minordomo-test_feature-1 | awk '{print $1}')
    [ "$after_sha" = "$bootstrap_sha" ]
}

@test "non-first task skips base branch merge" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q
    local before_sha
    before_sha=$(git ls-remote "$REMOTE" refs/heads/feature/minordomo-test_feature-1 | awk '{print $1}')

    # START_STAGE_NUM=2 → IS_FIRST_TASK=no
    START_STAGE_NUM="2"
    source "$REPO_ROOT/shared/setup-workspace.sh"

    local after_sha
    after_sha=$(git ls-remote "$REMOTE" refs/heads/feature/minordomo-test_feature-1 | awk '{print $1}')
    [ "$before_sha" = "$after_sha" ]
}

@test "merge that is already up to date succeeds without error" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q
    # feature/minordomo-test_feature-1 and bootstrap are at the same commit — already up to date

    # START_STAGE_NUM=1 → IS_FIRST_TASK=yes, but merge is a no-op
    START_STAGE_NUM="1"
    source "$REPO_ROOT/shared/setup-workspace.sh"
    # Test passes if the script exits cleanly
}

@test "reads the issue number from the epic key" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q

    source "$REPO_ROOT/shared/setup-workspace.sh"
    [ "$REPO" = "minordomo" ]
    [ "$GH_ISSUE_NUMBER" = "1" ]
    [ "$(git branch --show-current)" = "feature/minordomo-test_feature-1" ]
}

@test "looks up the issue of an epic with a key not derived from its title" {
    # Pre-create feature branch under the old-style key name
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-ofr" -q
    git -C "$work" push origin feature/minordomo-ofr -q

    export EPIC_KEY="minordomo-ofr"
    source "$REPO_ROOT/shared/setup-workspace.sh"
    [ "$GH_ISSUE_NUMBER" = "436" ]
    [ "$FEATURE_BRANCH" = "feature/minordomo-ofr" ]
}

@test "fails for a key that matches no issue" {
    export EPIC_KEY="minordomo-zzz"
    run bash -c "source '$REPO_ROOT/shared/setup-workspace.sh'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"epic-key:minordomo-zzz"* ]]
}

@test "fails with a clear error when EPIC_KEY is not set" {
    unset EPIC_KEY
    run bash -c "source '$REPO_ROOT/shared/setup-workspace.sh'"
    [ "$status" -ne 0 ]
    [[ "$output" == *"ERROR: EPIC_KEY is not set"* ]]
}

@test "resume-workspace.sh restores the environment in a new shell, with the token bound now" {
    local work="$BATS_TEST_TMPDIR/pre"
    git clone "$REMOTE" "$work" -q
    git -C "$work" checkout -b "feature/minordomo-test_feature-1" -q
    git -C "$work" push origin feature/minordomo-test_feature-1 -q
    cp "$REPO_ROOT/shared/setup-env.sh" shared/

    GH_TOKEN=old-token bash -c "source '$REPO_ROOT/shared/setup-workspace.sh'"
    run grep -E "old-token|STAGE_NUM" .worker-env.sh
    [ "$status" -eq 1 ]

    run env -u EPIC_KEY -u START_STAGE_NUM GH_APP_PSW=new-token STAGE_NUM=5 bash -c "
        source '$REPO_ROOT/shared/resume-workspace.sh' &&
        echo \"\$REPO \$EPIC_KEY \$GH_ISSUE_NUMBER \$STAGE_NUM \$AGENT_ROLE \$GIT_AUTHOR_NAME \$GH_TOKEN\" &&
        echo \"\$SHARED\" && git branch --show-current"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "minordomo minordomo-test_feature-1 1 5 worker minordomo new-token" ]
    [ "${lines[1]}" = "$BATS_TEST_TMPDIR/shared" ]
    [ "${lines[2]}" = "feature/minordomo-test_feature-1" ]
}
