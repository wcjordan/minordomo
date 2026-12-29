Document that `shared/pre-bash-guard.sh` matches the whole text of a command, not just the command being run.

Suggested content:

> The guard searches the full text of each Bash call, including commit messages and heredocs. A worker whose commit
> message mentions `git push` or `git rebase` is blocked, even though it isn't running either. Write such text to a file
> with the Write tool, and commit with `git commit -F <file>`.

Target: `CLAUDE.md`, under "Trust Model: Agent vs. Local Settings", next to the instructions for testing the guard.
