#!/usr/bin/env bash
# Trigger a Jenkins job via buildWithParameters.
# Usage: jenkins-trigger.sh <job-name> <epic-key> [<stage-num>]
# Reads JENKINS_USERNAME, JENKINS_API_KEY, ROOT_DOMAIN, BASE_BRANCH from environment.
# Exits non-zero with a descriptive error if the HTTP response is not 201 or any curl call fails.

set -euo pipefail

job_name="${1:?Usage: jenkins-trigger.sh <job-name> <epic-key> [<stage-num>]}"
epic_key="${2:?Usage: jenkins-trigger.sh <job-name> <epic-key> [<stage-num>]}"
stage_num="${3:-}"

: "${JENKINS_USERNAME:?JENKINS_USERNAME must be set}"
: "${JENKINS_API_KEY:?JENKINS_API_KEY must be set}"
: "${ROOT_DOMAIN:?ROOT_DOMAIN must be set}"
: "${BASE_BRANCH:?BASE_BRANCH must be set}"

url="https://jenkins.${ROOT_DOMAIN}/job/${job_name}/job/${BASE_BRANCH}/buildWithParameters?EPIC_KEY=${epic_key}"
if [[ -n "${stage_num}" ]]; then
    # The single-stage job names its stage parameter differently from the multi-stage one.
    stage_param="START_STAGE_NUM"
    if [[ "${job_name}" == "minordomo-step" ]]; then
        stage_param="STAGE_NUM"
    fi
    url="${url}&${stage_param}=${stage_num}"
fi

http_code=$(curl -s -o /dev/null -w "%{http_code}" -X POST \
    -u "${JENKINS_USERNAME}:${JENKINS_API_KEY}" \
    -H "Content-Length: 0" \
    "${url}") || {
    echo "ERROR: curl failed when triggering Jenkins job '${job_name}' with epic key '${epic_key}'" >&2
    exit 1
}

if [ "${http_code}" != "201" ]; then
    echo "ERROR: Jenkins job trigger returned HTTP ${http_code} (expected 201) for job '${job_name}' epic key '${epic_key}'" >&2
    exit 1
fi
