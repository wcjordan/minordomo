#!/usr/bin/env bash
# GET a path from Jenkins. Usage: jenkins-get.sh <path> [<tree>]
# Reads JENKINS_USERNAME, JENKINS_API_KEY, ROOT_DOMAIN from environment.
# Exits non-zero with the HTTP status on anything but 200.
# Errors must not contain credentials.

set -euo pipefail

path="${1:?Usage: jenkins-get.sh <path> [<tree>]}"
tree="${2:-}"

: "${JENKINS_USERNAME:?JENKINS_USERNAME must be set}"
: "${JENKINS_API_KEY:?JENKINS_API_KEY must be set}"
: "${ROOT_DOMAIN:?ROOT_DOMAIN must be set}"

url="https://jenkins.${ROOT_DOMAIN}/${path}"
tmpfile="$(mktemp)"
trap 'rm -f "${tmpfile}"' EXIT

curl_args=(-s --max-time 30 -u "${JENKINS_USERNAME}:${JENKINS_API_KEY}" -o "${tmpfile}" -w "%{http_code}")
if [[ -n "${tree}" ]]; then
    curl_args+=(-G --data-urlencode "tree=${tree}")
fi

http_code=$(curl "${curl_args[@]}" "${url}") || {
    curl_exit=$?
    echo "ERROR: curl failed (exit ${curl_exit}) for path '${path}'" >&2
    exit 1
}

if [[ "${http_code}" != "200" ]]; then
    echo "ERROR: Jenkins GET returned HTTP ${http_code} for path '${path}'" >&2
    code=$(( 10#${http_code} ))
    exit $(( code > 0 ? code : 1 ))
fi

cat "${tmpfile}"
