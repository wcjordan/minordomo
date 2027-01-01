# minordomo

Automated development pipeline. A scheduled **Majordomo** script (`shared/majordomo.py`) ingests GitHub Issues, drives them through planning (via a Planning Agent) and implementation (via Worker agents), and tracks state in the issues' labels and checklists.

See [`docs/GETTING_AROUND.md`](docs/GETTING_AROUND.md) for repo structure and stage overview, [`docs/WORKFLOWS.md`](docs/WORKFLOWS.md) for branching model and task prioritization, and [`CLAUDE.md`](CLAUDE.md) for agent trust model and implementation patterns.

---

## Architecture

```
GitHub Issues → Majordomo script (Jenkins cron, shared/majordomo.py)
                    ├── Planning Agent (Claude Code cloud session)
                    └── Worker Agent   (Jenkins job)
```

Majordomo runs on a schedule. On each run it:
1. Ingests new GH Issues → labels them for planning
2. Launches a Planning Agent for the highest-priority issue waiting for a plan
3. Adds an Implementation Stages checklist to the issue once its plan is approved
4. Launches a Worker Agent to implement the remaining stages of the top ready epic
5. Finalizes each epic's feature → main PR when all its stages are done (using Claude via `shared/run-finalizer.py`), and closes the issue after it merges

The Majordomo orchestration logic is a Python script; Claude is only used for planning (the planning agent) and PR finalization (the finalizer). The pipeline is fully operational: it ingests GH Issues, drives them through planning and implementation, and opens feature→main PRs. It also includes a planning priority guard, a stale claim sweep, and automatic cleanup of planning artifacts. Planned future work is captured in [`docs/FUTURE_WORK.md`](docs/FUTURE_WORK.md).

---

## Prerequisites

- Jenkins with the Kubernetes plugin
- GKE cluster with a node pool Jenkins can schedule pods on
- Google Artifact Registry repo at `us-east4-docker.pkg.dev/${GCP_PROJECT}/default-gar`
- `gh` CLI available in CI (bundled in the Docker image)

---

## One-Time Setup

### 1. Jenkins Credentials

These are provided by the `gcp-setup` repo. Add them in Jenkins → Manage Jenkins → Credentials:

| Credential ID | Type | Description |
|---|---|---|
| `claude-code-oauth-token` | Secret text | Claude Code OAuth token (`claude setup-token`) |
| `jenkins-api-key` | Secret text | Jenkins API key (generate at `<ROOT>/user/<username>/security/`) |
| `github-app` | GitHub App | GitHub App providing `GH_TOKEN` at runtime |
| `discord-webhook-url` | Secret text | Discord webhook for notifications; see [`docs/setup/discord-webhook-setup.md`](docs/setup/discord-webhook-setup.md) |
| `claude-org-id` | Secret text | Claude organization ID, used by the usage check |
| `aws-ses-access-key-id`, `aws-ses-secret-access-key` | Secret text | AWS keys for failure emails; see [`docs/setup/aws-ses-setup.md`](docs/setup/aws-ses-setup.md) |
| `jira-api-key` | Username with password | Still bound by the sweep job and failure notifications, so it must exist |
| `CLAUDE_ROUTINE_FIRE_URL_<REPO>`, `CLAUDE_ROUTINE_TOKEN_<REPO>` | Secret text | One pair per repo, for cloud planning; see [`docs/setup/claude-cloud-planner-setup.md`](docs/setup/claude-cloud-planner-setup.md) |
| `jenkins-gke-sa` | Secret file | GCP service account JSON with `roles/artifactregistry.writer` (build jobs only) |

### 2. Build and Push the Docker Image

All agents run inside a container built from `minordomo-container-builder/Dockerfile`. Build and push it before running Majordomo for the first time, and whenever the Dockerfile or `minordomo-container-builder/requirements.txt` changes.

Create a Jenkins pipeline job pointing to `minordomo-container-builder/Jenkinsfile` and trigger it manually. Or build locally:

```bash
# From repo root
docker build -f minordomo-container-builder/Dockerfile -t minordomo-image:local .

# Push to GAR (requires gcloud auth)
GAR_REPO="us-east4-docker.pkg.dev/${GCP_PROJECT}/default-gar"
docker tag minordomo-image:local ${GAR_REPO}/minordomo-image:latest
docker push ${GAR_REPO}/minordomo-image:latest
```

### 3. Create Jenkins Pipeline Jobs

| Job name | Jenkinsfile path | Trigger |
|---|---|---|
| `majordomo` | `majordomo/Jenkinsfile` | Cron, every 30 minutes (`main` branch only) |
| `majordomo-build-runner` | `minordomo-container-builder/Jenkinsfile` | Weekly cron (Sundays ~2 AM); manual as needed |
| `minordomo-steps` | `minordomo-steps/Jenkinsfile` | Triggered by Majordomo |
| `minordomo-step` | `minordomo-step/Jenkinsfile` | Manual; runs a single stage, interactively by default |
| `minordomo-sweep` | `minordomo-sweep/Jenkinsfile` | Cron, every 4 hours |

For each: New Item → Pipeline → "Pipeline script from SCM" → point to this repo and the Jenkinsfile path above.
For each Jenkins pipeline:
- Under the GitHub branch source, setup:
  - Filter by name
  - Status Check Properties → Skip publishing status checks
- Under Property strategy:
  - Suppress automatic SCM triggering
- Discard old items
  - Days to keep old items: 60

### 4. Create the Claude Code Routines

The planning agent and the Librarian run as Claude Code cloud sessions. See [`docs/setup/claude-cloud-planner-setup.md`](docs/setup/claude-cloud-planner-setup.md) and [`docs/setup/librarian-scheduled-task-setup.md`](docs/setup/librarian-scheduled-task-setup.md).

---

## Configuration

`shared/config.yaml` is the central config file read on every Majordomo run.

```yaml
allowed_gh_users:        # GitHub users whose issues Majordomo will process
  - wcjordan
  - jenkins-flipperkid

base_branch: main        # branch that new feature branches are created from

projects:                # repos tracked
  - repo: minordomo
  ...

schedule:                # when Majordomo may run (shared/check-schedule.py)
  allowed_days: [Mon, Tue, Wed, Thu, Fri, Sat, Sun]
  allowed_hours: ["00:00-23:59"]
  timezone: America/New_York

usage:                   # skip runs at or above this weekly Claude usage (shared/check-usage.py)
  weekly_threshold_pct: 85

failure_issues:          # sweep job: when to file issues for recurring failures
  window_days: 1         # how far back to look for failed runs
  min_runs: 2            # minimum runs before filing an issue (1 if retried: false)
  max_new_per_sweep: 3   # max new issues created per sweep run
  max_open: 10           # hold back if this many pipeline-failure issues are already open
```

To add a new repo: add an entry to `projects`, then create its routine and credentials as described in [`docs/setup/claude-cloud-planner-setup.md`](docs/setup/claude-cloud-planner-setup.md).

---

## Local Development

Local `claude` / Claude Code usage in this repo uses `.claude/settings.local.json`, not `shared/agent-settings.json`. The agent settings are only deployed inside Jenkins job containers.

```bash
make test   # shellcheck, prompt validation, setup dry run, safety rules check, bats unit tests
```
