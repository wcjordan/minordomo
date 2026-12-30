// Shared worker pipeline for the single-stage job (minordomo-step).
//
// GitHub App tokens expire after an hour, and Jenkins only guarantees about 45 minutes when it binds
// one. So the token is bound separately for each part of the run, never once around the whole job.
def GAR_HOST = 'us-east4-docker.pkg.dev'
def GAR_REPO = "${GAR_HOST}/${env.GCP_PROJECT}/default-gar"

def agentStageName  = 'Worker'
def agentPromptPath = '../minordomo-step/system-prompt.md'

properties([parameters([
    string(name: 'EPIC_KEY', description: 'Epic key for this pipeline run', trim: true),
    string(name: 'STAGE_NUM', description: 'Stage number to run (single-stage job)', trim: true),
    booleanParam(name: 'INTERACTIVE_MODE', defaultValue: true, description: 'Run worker interactively')
])])

def isInteractiveWorker = params.INTERACTIVE_MODE
env.INTERACTIVE_MODE = isInteractiveWorker ? 'true' : 'false'

// Binds a fresh GitHub App token. Wrap single sh steps in it; resume-workspace.sh exports GH_TOKEN from it.
def withGitHubToken(Closure body) {
    withCredentials([usernamePassword(credentialsId: 'github-app', usernameVariable: 'GH_APP_USR', passwordVariable: 'GH_APP_PSW')]) {
        body()
    }
}

def workerPodYaml = """
apiVersion: v1
kind: Pod
spec:
  securityContext:
    fsGroup: 1000
  containers:
  - name: worker
    image: ${GAR_REPO}/minordomo-image:latest
    command: [cat]
    tty: true
    resources:
      requests:
        cpu: "500m"
        memory: "1Gi"
      limits:
        cpu: "1000m"
        memory: "2Gi"
"""

timestamps {
    try {
        podTemplate(yaml: workerPodYaml) {
            node(POD_LABEL) {
                stage(agentStageName) {
                    def stageBody = {
                        withCredentials([
                            string(credentialsId: 'claude-code-oauth-token', variable: 'CLAUDE_CODE_OAUTH_TOKEN'),
                        ]) {
                            checkout scm
                            container('worker') {
                                script {
                                    withCredentials([string(credentialsId: 'discord-webhook-url', variable: 'DISCORD_WEBHOOK_URL')]) {
                                        int workerExit = 0
                                        withEnv(["START_STAGE_NUM=${params.STAGE_NUM ?: ''}", "AGENT_PROMPT_PATH=${agentPromptPath}"]) {
                                            withGitHubToken {
                                                sh '''
                                                    set -euo pipefail
                                                    source shared/bootstrap.sh
                                                    git rev-parse HEAD > /tmp/stage-base-sha.txt
                                                '''
                                            }

                                            withGitHubToken {
                                                if (isInteractiveWorker) {
                                                    workerExit = sh(returnStatus: true, script: '''
                                                        set -euo pipefail
                                                        source shared/resume-workspace.sh

                                                        CLAUDE_EXIT=0
                                                        cat "$AGENT_PROMPT_PATH" > /tmp/system-prompt.md
                                                        bash ../shared/run-claude.sh || CLAUDE_EXIT=$?

                                                        TRANSCRIPT_PATH=$(cat /tmp/claude-transcript-path.txt 2>/dev/null || echo "")
                                                        python3 "$SHARED/report-token-usage.py" --transcript "$TRANSCRIPT_PATH" 2>&1 | tee /tmp/prompt-output.txt || true
                                                        exit $CLAUDE_EXIT
                                                    ''')
                                                } else {
                                                    workerExit = sh(returnStatus: true, script: '''
                                                        set -euo pipefail
                                                        source shared/resume-workspace.sh

                                                        CLAUDE_EXIT=0
                                                        claude -p "$(cat "$AGENT_PROMPT_PATH")" --output-format json \\
                                                            > /tmp/claude-output.json || CLAUDE_EXIT=$?

                                                        python3 "$SHARED/report-token-usage.py" /tmp/claude-output.json 2>&1 | tee /tmp/prompt-output.txt || true
                                                        exit $CLAUDE_EXIT
                                                    ''')
                                                }
                                            }

                                            // Publish the stage: commit on the feature branch, epic PR, tick checklist.
                                            // The worker may have outlived its token, so publish with a new one.
                                            if (workerExit == 0) {
                                                withGitHubToken {
                                                    workerExit = sh(returnStatus: true, script: '''
                                                        set -euo pipefail
                                                        source shared/resume-workspace.sh

                                                        PUBLISH_EXIT=0
                                                        "$SHARED/publish-stage.sh" "$(cat /tmp/stage-base-sha.txt)" /tmp/prompt-output.txt \\
                                                            > /tmp/publish-output.txt || PUBLISH_EXIT=$?
                                                        cat /tmp/publish-output.txt >> /tmp/prompt-output.txt
                                                        exit $PUBLISH_EXIT
                                                    ''')
                                                }
                                            }
                                        }

                                        // Notify before the error checks so a failed push or a run with errors still announces opened PRs.
                                        sh 'node shared/notify-pr-discord.js /tmp/prompt-output.txt || true'
                                        if (isInteractiveWorker) {
                                            sh '''
                                                TRANSCRIPT_PATH=$(cat /tmp/claude-transcript-path.txt 2>/dev/null || echo "")
                                                python3 shared/check-run-errors.py --transcript "$TRANSCRIPT_PATH" /tmp/prompt-output.txt
                                            '''
                                        }
                                        if (workerExit != 0) {
                                            error("worker job failed with exit code ${workerExit}")
                                        }
                                    }
                                }
                                def output = sh(
                                    script: 'cat /tmp/prompt-output.txt 2>/dev/null || true',
                                    returnStdout: true
                                ).trim()
                                if (output) currentBuild.description = output
                                def hasErrors = sh(
                                    script: 'python3 shared/check-run-errors.py /tmp/prompt-output.txt',
                                    returnStatus: true
                                ) == 1
                                if (hasErrors) currentBuild.result = 'FAILURE'
                            }
                        }
                    }

                    if (isInteractiveWorker) {
                        stageBody()
                    } else {
                        timeout(time: 120, unit: 'MINUTES') {
                            stageBody()
                        }
                    }
                }
            }
        }

    } catch (err) {
        currentBuild.result = 'FAILURE'
        throw err
    } finally {
        if (currentBuild.result == 'FAILURE') {
            notifyFailure()
        }
    }
}
