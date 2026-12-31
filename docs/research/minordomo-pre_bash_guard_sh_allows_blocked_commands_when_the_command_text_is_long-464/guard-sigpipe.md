# Why the guard misses matches in long commands

- `matches()` in `shared/pre-bash-guard.sh` pipes `echo "$COMMAND"` into `grep -qE` under `set -uo pipefail`. `grep -q`
  exits at the first match; if `echo` is still writing, it gets SIGPIPE and the pipeline returns non-zero, so the match
  is lost and the command is allowed.
- Every rule, generated or hardcoded, goes through `matches()`, so fixing it fixes all of them.
- `matches()` is outside the generated section, so `shared/generate-safety-rules.sh` and `shared/safety-rules.yaml`
  need no change.
- No other script in `shared/` pipes into `grep -q`. Some bats tests do, on short output; they are not affected.

## Measurements

`git push --force origin main` on the first line, then comment lines as padding. 20 runs each, in a cloud session:

| Padding (bytes) | Current: allowed | Here-string: allowed |
|---|---|---|
| 0 | 0 | 0 |
| 1,000 | 0 | 0 |
| 60,000 | 1 | 0 |
| 200,000 | 20 | 0 |
| 2,000,000 | 20 | 0 |

At 200,000 bytes the bug showed on every run, so a test of that size reliably catches it.

## Test notes

- The `guard` helper in `test/bats/pre-bash-guard.bats` puts its argument straight into a JSON string, so newlines must
  be passed as a literal `\n`.
- `guard` is a function and `echo` is a builtin, so the 128 KiB limit on one argument to an external program does not
  apply. Passing the long command to `bash -c`, as the `AGENT_ROLE` tests do, would hit it.
- shellcheck and bats were not installed in the planning session, so neither was run there.
