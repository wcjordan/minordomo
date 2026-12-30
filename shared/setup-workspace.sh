#!/usr/bin/env bash
# Shared workspace setup for worker agents.
# Source from an agent-specific wrapper — do not source directly.
#
# Requires: EPIC_KEY, START_STAGE_NUM, GH_TOKEN, BASE_BRANCH env vars
# Exports:  REPO, EPIC_KEY, FEATURE_BRANCH, GH_ISSUE_NUMBER, STAGE_NUM, SHARED, AGENT_ROLE
# Writes:   .worker-env.sh in the workspace root, for resume-workspace.sh in later Jenkins sh steps

set -euo pipefail

# Pin SHARED to the workspace root before cd-ing into the target repo.
# Used by infrastructure scripts and system prompts; must not resolve relative to the target repo.
export SHARED
SHARED="$(pwd)/shared"

# Always a worker — export so downstream scripts and hooks (e.g. pre-bash-guard.sh) can detect role.
export AGENT_ROLE=worker

# Derive REPO and GH_ISSUE_NUMBER from EPIC_KEY.
# EPIC_KEY format: <repo>-<slug_with_underscores>-<issue_number>
# The last segment after '-' is the numeric issue number; repo is a known prefix.
# An epic whose key was not derived from its title keeps its original key (e.g. minordomo-ofr),
# and its issue number is looked up by the epic-key label.
export EPIC_KEY REPO GH_ISSUE_NUMBER STAGE_NUM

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

STAGE_NUM="${START_STAGE_NUM:-}"

# Wire up git credential helper so plain git commands can auth via GH_TOKEN.
gh auth setup-git

# Set git committer identity (required for merge commits).
# Use env vars rather than --global so local test runs don't overwrite the user's git config.
export GIT_AUTHOR_NAME="minordomo"
export GIT_COMMITTER_NAME="minordomo"
export GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL
GIT_AUTHOR_EMAIL="$(echo "${ROOT_DOMAIN}" | cut -d. -f1)@gmail.com"
GIT_COMMITTER_EMAIL="${GIT_AUTHOR_EMAIL}"

export FEATURE_BRANCH
FEATURE_BRANCH="feature/${EPIC_KEY}"

# Save the environment for resume-workspace.sh. Leave out GH_TOKEN, which expires, and STAGE_NUM,
# which changes between steps.
declare -px SHARED AGENT_ROLE EPIC_KEY REPO GH_ISSUE_NUMBER FEATURE_BRANCH \
    GIT_AUTHOR_NAME GIT_COMMITTER_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL > .worker-env.sh

# Clone the target repo and cd into it.
gh repo clone "wcjordan/${REPO}" "${REPO}"
cd "${REPO}"

echo "Derived REPO=${REPO} EPIC_KEY=${EPIC_KEY} FEATURE_BRANCH=${FEATURE_BRANCH} STAGE_NUM=${STAGE_NUM}"

# Reset HEAD to avoid conflicts when switching branches. This is a no-op if the repo is already clean.
git reset --hard

# Check out the feature branch (must already exist on the remote).
git checkout "${FEATURE_BRANCH}"

# Detect if this is the first implementation stage of the epic.
IS_FIRST_TASK=$([[ "${START_STAGE_NUM:-0}" == "1" ]] && echo "yes" || echo "no")

if [[ "$IS_FIRST_TASK" == "yes" ]]; then
    git fetch origin "${BASE_BRANCH}"
    git merge "origin/${BASE_BRANCH}" -m "chore: merge ${BASE_BRANCH} into ${FEATURE_BRANCH} before first implementation stage"
    git push origin "${FEATURE_BRANCH}"
fi
