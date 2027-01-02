#!/usr/bin/env bash
# Run each .bats file in a directory in its own bats process, several at a time.
# Tests within a file run in order. Needs no GNU parallel; works with bash 3.2.
#
# Usage: bash test/run-bats.sh [dir]     (default: test/bats)
#
# Environment:
#   BATS_JOBS  Number of files to run at once (default: one per CPU)
#
# Exits non-zero if any file fails or leaves no result, or if there are no files.
set -euo pipefail

if [ $# -gt 0 ]; then
    DIR="$1"
else
    DIR="$(dirname "${BASH_SOURCE[0]}")/bats"
fi

JOBS="${BATS_JOBS:-$(getconf _NPROCESSORS_ONLN)}"
if ! [[ "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "run-bats: BATS_JOBS must be a positive whole number, got '$JOBS'" >&2
    exit 1
fi

shopt -s nullglob
files=("$DIR"/*.bats)
shopt -u nullglob
if [ "${#files[@]}" -eq 0 ]; then
    echo "run-bats: no .bats files in $DIR" >&2
    exit 1
fi

RESULTS_DIR="$(mktemp -d)"
export RESULTS_DIR
trap 'rm -rf "$RESULTS_DIR"' EXIT

count_tests() { grep -cE '^(not )?ok [0-9]+' "$1" || true; }

# Always returns 0, because xargs stops early if a command is killed or exits 255.
# The .status file says whether the bats file passed.
run_file() {
    local name start=$SECONDS status=0 result=PASS
    name="$(basename "$1")"
    bats --tap "$1" > "$RESULTS_DIR/$name.log" 2>&1 || status=$?
    [ "$status" -eq 0 ] || result=FAIL
    printf '  %s  %s (%s tests, %ss)\n' "$result" "$name" \
        "$(count_tests "$RESULTS_DIR/$name.log")" "$((SECONDS - start))"
    echo "$status" > "$RESULTS_DIR/$name.status"
}
export -f count_tests run_file

# Largest files first, so that a slow file doesn't start last.
# shellcheck disable=SC2012,SC2016  # ls is the portable way to sort by size; $1 is for the inner bash
ls -S "${files[@]}" | tr '\n' '\0' \
    | xargs -0 -n 1 -P "$JOBS" bash -c 'run_file "$1"' _ || true

total=0
failed=()
for file in "${files[@]}"; do
    name="$(basename "$file")"
    log="$RESULTS_DIR/$name.log"
    if [ -f "$log" ]; then
        total=$((total + $(count_tests "$log")))
    fi
    if [ ! -s "$RESULTS_DIR/$name.status" ]; then
        failed+=("$name (no result)")
    elif [ "$(cat "$RESULTS_DIR/$name.status")" != 0 ]; then
        failed+=("$name")
    else
        continue
    fi
    echo
    echo "--- $name ---"
    [ ! -f "$log" ] || cat "$log"
done

echo
echo "Ran ${#files[@]} files, $total tests"

if [ "${#failed[@]}" -gt 0 ]; then
    echo "Failed files:"
    printf '  %s\n' "${failed[@]}"
    exit 1
fi
