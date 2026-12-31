# Block forbidden commands however long the command text is

GitHub issue: #464

`matches()` in `shared/pre-bash-guard.sh` runs `echo "$COMMAND" | grep -qE "$1"` with `pipefail` set. When `grep -q`
exits at its first match while `echo` is still writing, `echo` gets SIGPIPE, the pipeline fails, and the guard allows a
command it should block. Every rule uses `matches()`, so all of them are affected.

## Stage 1: Match without a pipe in pre-bash-guard.sh

### Description

In `shared/pre-bash-guard.sh`, replace the body of `matches()` with a here-string, and add a short comment saying why it
must not be a pipe:

```bash
# Not a pipe: grep -q exits at the first match, and with pipefail the writer's SIGPIPE would turn that match into a miss.
matches() {
    grep -qE "$1" <<< "$COMMAND"
}
```

`matches()` is outside the generated section, so leave `shared/safety-rules.yaml` and `shared/generate-safety-rules.sh`
alone.

Add two tests to `test/bats/pre-bash-guard.bats`, using the existing `guard` helper. Build about 200,000 bytes of
comment-line padding, with each newline written as a literal `\n` because the helper puts its argument straight into a
JSON string. For example:

```bash
padding=$(printf '\\n# padding line%.0s' {1..13000})
```

- A long command whose first line is `git push --force origin main` is blocked. The forbidden text must come first,
  since the bug needs `grep` to exit before the rest is written.
- A long command whose first line is `git push origin main` is allowed.

Write the tests before the fix and confirm that the first one fails against the old `matches()`.

### Acceptance Criteria

- `matches()` has no pipeline, and a comment explains why.
- The guard exits 2 for `git push --force origin main` followed by about 200,000 bytes of padding.
- The guard exits 0 for `git push origin main` followed by the same padding.
- The new blocking test fails against the old `matches()` and passes with the fix.
- `make test` passes, with no SC2337 warning from shellcheck versions that have that check.
