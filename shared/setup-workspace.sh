#!/usr/bin/env bash
# Shared workspace setup for majordomo agents.
# Source from an agent-specific wrapper — do not source directly.
# Usage: source shared/setup-workspace.sh <mode>
#   worker   — feature branch must exist; checks it out (stages are commits on the feature branch)
#   planning — creates feature branch if missing; resumes task branch if it exists
#
# Requires: BEADS_TASK_ID, GH_TOKEN, BASE_BRANCH env vars
# Exports:  REPO, EPIC_KEY, BEADS_STORY_ID, FEATURE_BRANCH, GH_ISSUE_NUMBER, STAGE_NUM

set -euo pipefail

MODE="${1:?Usage: source setup-workspace.sh <worker|planning>}"

# Export AGENT_ROLE so downstream scripts and hooks (e.g. pre-bash-guard.sh) can detect
# the agent type without re-parsing the MODE argument.
export AGENT_ROLE
if [[ "$MODE" == "worker" ]]; then
    AGENT_ROLE="worker"
else
    AGENT_ROLE="planning"
fi

# Pin BEADS_DIR and SHARED to the workspace root before cd-ing into the target repo.
# Both are used by infrastructure scripts and system prompts; they must not resolve
# relative to the target repo (which may be on a feature branch or lack shared/ entirely).
export BEADS_DIR SHARED
BEADS_DIR="$(pwd)/.beads"
SHARED="$(pwd)/shared"

# Derive story bead ID, GH_ISSUE_NUMBER, and REPO.
# Two paths:
#   GH-only (BEADS_TASK_ID is empty): parse REPO and GH_ISSUE_NUMBER from EPIC_KEY directly.
#   Beads path (BEADS_TASK_ID is set): initialize the beads workspace, then look up via get-story-key.sh.
export EPIC_KEY BEADS_STORY_ID REPO GH_ISSUE_NUMBER STAGE_NUM
BEADS_STORY_ID=""

if [[ -z "${BEADS_TASK_ID:-}" ]]; then
    # GH-only path: EPIC_KEY is already set by the caller (e.g. from planning Jenkinsfile).
    # EPIC_KEY format: <repo>-<slug_with_underscores>-<issue_number>
    # The last segment after '-' is the numeric issue number; repo is a known prefix.
    # An epic migrated from beads keeps its Story bead ID (e.g. minordomo-ofr) as its key, so its
    # issue number is looked up by the epic-key label below.
    if [[ -z "${EPIC_KEY:-}" ]]; then
        echo "ERROR: EPIC_KEY is not set. Either the job was started without it, or this is the first run since" \
            "the Jenkinsfile's parameters changed: Jenkins drops parameters it does not know yet, and only learns" \
            "them from this run. Trigger the job again with EPIC_KEY and the stage number." >&2
        exit 1
    fi
    epic_without_issue="${EPIC_KEY%-*}"
    REPO=$(python3 -c "
import sys, yaml
with open('$(dirname "${BASH_SOURCE[0]}")/config.yaml') as f:
    config = yaml.safe_load(f)
epic_without_issue = '$epic_without_issue'
for p in config.get('projects', []):
    repo = p['repo']
    if epic_without_issue == repo or epic_without_issue.startswith(repo + '-'):
        print(repo)
        sys.exit(0)
sys.exit(1)
") || {
        echo "ERROR: could not derive REPO from EPIC_KEY=${EPIC_KEY} — no matching project in config.yaml" >&2
        exit 1
    }
    GH_ISSUE_NUMBER="${EPIC_KEY##*-}"
    if [[ ! "$GH_ISSUE_NUMBER" =~ ^[0-9]+$ ]]; then
        GH_ISSUE_NUMBER=$(gh api "/repos/wcjordan/${REPO}/issues?labels=epic-key:${EPIC_KEY}&state=all" \
            --jq '.[0].number // empty')
        if [[ -z "$GH_ISSUE_NUMBER" ]]; then
            echo "ERROR: no issue in ${REPO} has the label epic-key:${EPIC_KEY}" >&2
            exit 1
        fi
    fi
    STAGE_NUM=""
else
    # Beads path: initialize the beads workspace so we can look up task details before cloning.
    [ -d .beads ] && chmod 700 .beads
    bd bootstrap --quiet
    bd dolt show
    bd dolt pull

    { read -r BEADS_STORY_ID; read -r GH_ISSUE_NUMBER; read -r REPO; } \
        < <("$(dirname "${BASH_SOURCE[0]}")/get-story-key.sh" "${BEADS_TASK_ID}")

    # Attempt to derive GH-based EPIC_KEY from the actual GH issue title.
    # Falls back to the beads STORY_BEAD_ID if the GH API call fails.
    GH_ISSUE_TITLE=$(gh api "/repos/wcjordan/${REPO}/issues/${GH_ISSUE_NUMBER}" \
        | python3 -c "import json,sys; print(json.load(sys.stdin).get('title',''))" 2>/dev/null) || true
    if [[ -n "${GH_ISSUE_TITLE:-}" ]]; then
        EPIC_KEY=$("$(dirname "${BASH_SOURCE[0]}")/gh-epic-key.sh" "$REPO" "$GH_ISSUE_NUMBER" "$GH_ISSUE_TITLE")
    else
        EPIC_KEY="$BEADS_STORY_ID"
    fi
fi

# Wire up git credential helper so plain git commands can auth via GH_TOKEN.
gh auth setup-git

# Set git committer identity (required for merge commits).
# Use env vars rather than --global so local test runs don't overwrite the user's git config.
export GIT_AUTHOR_NAME="minordomo"
export GIT_COMMITTER_NAME="minordomo"
export GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL
GIT_AUTHOR_EMAIL="$(echo "${ROOT_DOMAIN}" | cut -d. -f1)@gmail.com"
GIT_COMMITTER_EMAIL="${GIT_AUTHOR_EMAIL}"

# Clone the target repo and cd into it.
gh repo clone "wcjordan/${REPO}" "${REPO}"
cd "${REPO}"

# Derive PARENT_ID and STAGE_NUM.
# GH path: STAGE_NUM comes from START_STAGE_NUM job parameter (BEADS_TASK_ID absent).
# Beads path: STAGE_NUM and PARENT_ID parsed from bead title/metadata.
PARENT_ID=""
if [[ -n "${BEADS_TASK_ID:-}" ]]; then
    _BEAD_JSON=$(bd show "${BEADS_TASK_ID}" --json)
    PARENT_ID=$(echo "$_BEAD_JSON" | python3 -c "import json,sys; t=json.load(sys.stdin); print(t[0].get('parent') or '')")
    STAGE_NUM=$(echo "$_BEAD_JSON" | python3 -c "
import json, sys, re
t = json.load(sys.stdin)
title = t[0].get('title', '')
m = re.search(r'Stage (\d+):', title)
print(m.group(1) if m else '')
" 2>/dev/null) || STAGE_NUM=""
else
    STAGE_NUM="${START_STAGE_NUM:-}"
fi

# FEATURE_BRANCH: prefer the new EPIC_KEY-based name, but fall back to the old BEADS_STORY_ID
# name when the old branch already exists on the remote (avoids breaking an in-flight PR).
export FEATURE_BRANCH
FEATURE_BRANCH="feature/${EPIC_KEY}"
if ! git ls-remote --exit-code origin "${FEATURE_BRANCH}" > /dev/null 2>&1; then
    OLD_FEATURE="feature/${BEADS_STORY_ID}"
    if [[ "${OLD_FEATURE}" != "${FEATURE_BRANCH}" ]] \
            && git ls-remote --exit-code origin "${OLD_FEATURE}" > /dev/null 2>&1; then
        FEATURE_BRANCH="$OLD_FEATURE"
    fi
fi

echo "Derived REPO=${REPO} EPIC_KEY=${EPIC_KEY} BEADS_STORY_ID=${BEADS_STORY_ID} FEATURE_BRANCH=${FEATURE_BRANCH} STAGE_NUM=${STAGE_NUM}"

# Reset HEAD to avoid conflicts when switching branches. This is a no-op if the repo is already clean.
git reset --hard

# Feature branch: planning creates it from main if missing; worker assumes it exists.
# FEATURE_BRANCH was already resolved above (new EPIC_KEY form or old BEADS_STORY_ID fallback).
if [[ "$MODE" == "planning" ]]; then
    if git ls-remote --exit-code origin "${FEATURE_BRANCH}" > /dev/null 2>&1; then
        git checkout "${FEATURE_BRANCH}"
    else
        git checkout -b "${FEATURE_BRANCH}" "origin/${BASE_BRANCH}"
        git push -u origin "${FEATURE_BRANCH}"
    fi
else
    git checkout "${FEATURE_BRANCH}"

    # Detect if this is the first implementation stage of the Epic.
    # GH path: first stage when START_STAGE_NUM == 1.
    # Beads path: first stage when no sibling stage beads are already closed.
    if [[ -n "${BEADS_TASK_ID:-}" ]]; then
        CLOSED_SIBLINGS=0
        if [ -n "$PARENT_ID" ]; then
            CLOSED_SIBLINGS=$(bd list --parent "$PARENT_ID" --status=closed --json 2>/dev/null \
                | python3 -c "
import json, sys
tasks = json.load(sys.stdin)
stage_tasks = [t for t in tasks if t.get('title', '').startswith('Stage')]
print(len(stage_tasks))
" 2>/dev/null || echo "0")
        fi
        IS_FIRST_TASK=$([[ "${CLOSED_SIBLINGS}" -eq 0 ]] && echo "yes" || echo "no")
    else
        IS_FIRST_TASK=$([[ "${START_STAGE_NUM:-0}" == "1" ]] && echo "yes" || echo "no")
    fi

    if [[ "$IS_FIRST_TASK" == "yes" ]]; then
        git fetch origin "${BASE_BRANCH}"
        git merge "origin/${BASE_BRANCH}" -m "chore: merge ${BASE_BRANCH} into ${FEATURE_BRANCH} before first implementation stage"
        git push origin "${FEATURE_BRANCH}"
    fi
fi

# Task branch (planning only): resume an existing branch because the Needs Input cycle re-triggers
# planning on the same task (research notes from the first run must survive). Workers stay on the
# feature branch: publish-stage.sh turns each stage into one commit there, and work from a failed
# stage goes to a partial/ branch instead, so a retry always starts clean.
# Branch name uses task/${EPIC_KEY} (GH form); if old task/${BEADS_TASK_ID} exists and the new
# form doesn't, check out the old branch and rename it.
if [[ "$MODE" == "planning" ]]; then
    NEW_TASK_BRANCH="task/${EPIC_KEY}"
    if git ls-remote --exit-code origin "${NEW_TASK_BRANCH}" > /dev/null 2>&1; then
        git checkout "${NEW_TASK_BRANCH}"
        git pull
    elif [[ -n "${BEADS_TASK_ID:-}" ]]; then
        OLD_TASK_BRANCH="task/${BEADS_TASK_ID}"
        if [[ "${OLD_TASK_BRANCH}" != "${NEW_TASK_BRANCH}" ]] \
                && git ls-remote --exit-code origin "${OLD_TASK_BRANCH}" > /dev/null 2>&1; then
            git checkout "${OLD_TASK_BRANCH}"
            git pull
            git branch -m "${NEW_TASK_BRANCH}"
            git push -q origin "HEAD:refs/heads/${NEW_TASK_BRANCH}"
            git push -q origin --delete "${OLD_TASK_BRANCH}" || true
        else
            git checkout -b "${NEW_TASK_BRANCH}"
        fi
    else
        git checkout -b "${NEW_TASK_BRANCH}"
    fi
fi
