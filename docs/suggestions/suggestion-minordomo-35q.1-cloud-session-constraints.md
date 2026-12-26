Cloud session constraints: gh subcommands blocked, branch naming, and single-repo hook loading

Document in CLAUDE.md or docs/GETTING_AROUND.md that cloud sessions (scheduled tasks / routines) have three important constraints versus Jenkins:

1. `gh issue`, `gh pr`, and GraphQL calls are blocked. Use `gh api` REST calls instead.
2. Cloud sessions default to pushing branches with a `claude/` prefix. Prompts must explicitly instruct Claude to use a different branch name (e.g. `task/<id>`).
3. Single-repo sessions auto-load the repo's CLAUDE.md and `.claude/settings.json` (including hooks). Multi-repo sessions load neither. When safety hooks like `pre-bash-guard.sh` are needed, prefer single-repo sessions and enforce rules inline in the prompt if no hook is loaded.

Target document: `CLAUDE.md` (trust model section) or a new `docs/setup/cloud-sessions.md` overview page.
