// Shared worker pipeline for the single-stage job (minordomo-step).
//
// A Jenkinsfile must save the run log to currentBuild.description before anything can fail the
// job, because the sweep and the failure email both read it. Here it is saved in the inner
// finally block so that any failure (worker, publish, setup) is captured before the pod is lost.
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
    // Track the current step for the pod-lost fallback in the outer catch.
    def currentStep = 'start_pod'
    try {
        podTemplate(yaml: workerPodYaml) {
            node(POD_LABEL) {
                stage(agentStageName) {
                    def stageBody = {
                        withCredentials([
                            string(credentialsId: 'claude-code-oauth-token', variable: 'CLAUDE_CODE_OAUTH_TOKEN'),
                            string(credentialsId: 'discord-webhook-url', variable: 'DISCORD_WEBHOOK_URL'),
                        ]) {
                            checkout scm
                            container('worker') {
                                script {
                                    int workerExit = 0
                                    def stageNum = params.STAGE_NUM ?: '1'
                                    def stageReport = "/tmp/prompt-output-stage${stageNum}.txt"
                                    def stageOutput = '/tmp/claude-output.json'

                                    try {
                                        currentStep = 'setup_workspace'

                                        def setupExit
                                        withGitHubToken {
                                            setupExit = sh(returnStatus: true, script: '''
                                                set +x
                                                set -o pipefail
                                                source shared/bootstrap.sh 2>&1 | tee /tmp/setup-output.txt
                                            ''')
                                        }
                                        if (setupExit != 0) {
                                            sh "shared/write-job-error.sh /tmp/job-error.txt setup_workspace setup_failed /tmp/setup-output.txt"
                                            workerExit = setupExit
                                        } else {
                                            withGitHubToken {
                                                sh '''
                                                    set -euo pipefail
                                                    source shared/resume-workspace.sh
                                                    git rev-parse HEAD > /tmp/stage-base-sha.txt
                                                '''
                                            }

                                            currentStep = 'run_stage'

                                            withEnv(["START_STAGE_NUM=${params.STAGE_NUM ?: ''}", "AGENT_PROMPT_PATH=${agentPromptPath}", "STAGE_OUTPUT=${stageOutput}", "STAGE_REPORT=${stageReport}"]) {
                                                try {
                                                    withGitHubToken {
                                                        if (isInteractiveWorker) {
                                                            workerExit = sh(returnStatus: true, script: '''
                                                                set -euo pipefail
                                                                source shared/resume-workspace.sh

                                                                CLAUDE_EXIT=0
                                                                cat "$AGENT_PROMPT_PATH" > /tmp/system-prompt.md
                                                                bash ../shared/run-claude.sh || CLAUDE_EXIT=$?

                                                                TRANSCRIPT_PATH=$(cat /tmp/claude-transcript-path.txt 2>/dev/null || echo "")
                                                                python3 "$SHARED/report-token-usage.py" --transcript "$TRANSCRIPT_PATH" 2>&1 | tee "$STAGE_REPORT" || true
                                                                exit $CLAUDE_EXIT
                                                            ''')
                                                        } else {
                                                            workerExit = sh(returnStatus: true, script: '''
                                                                set -euo pipefail
                                                                source shared/resume-workspace.sh

                                                                CLAUDE_EXIT=0
                                                                claude -p "$(cat "$AGENT_PROMPT_PATH")" --output-format json \
                                                                    > "$STAGE_OUTPUT" || CLAUDE_EXIT=$?

                                                                python3 "$SHARED/report-token-usage.py" "$STAGE_OUTPUT" 2>&1 | tee "$STAGE_REPORT" || true
                                                                exit $CLAUDE_EXIT
                                                            ''')
                                                        }
                                                    }
                                                } catch (org.jenkinsci.plugins.workflow.steps.FlowInterruptedException abortEx) {
                                                    withGitHubToken {
                                                        sh(returnStatus: true, script: '''
                                                            set +e
                                                            source shared/resume-workspace.sh 2>/dev/null || true
                                                            "$SHARED/push-partial-work.sh" "job aborted or timed out" 2>&1 || true
                                                        ''')
                                                    }
                                                    throw abortEx
                                                }
                                                if (workerExit != 0) {
                                                    withGitHubToken {
                                                        if (isInteractiveWorker) {
                                                            sh(returnStatus: true, script: """
                                                                set -euo pipefail
                                                                source shared/resume-workspace.sh
                                                                python3 "\$SHARED/handle-worker-exit.py" --manual "\$STAGE_REPORT" "${workerExit}"
                                                            """)
                                                        } else {
                                                            sh(returnStatus: true, script: """
                                                                set -euo pipefail
                                                                source shared/resume-workspace.sh
                                                                python3 "\$SHARED/handle-worker-exit.py" --manual "\$STAGE_REPORT" "${workerExit}" "\$STAGE_OUTPUT"
                                                            """)
                                                        }
                                                    }
                                                }

                                                // The worker may have outlived its token, so publish with a new one.
                                                if (workerExit == 0) {
                                                    withGitHubToken {
                                                        workerExit = sh(returnStatus: true, script: '''
                                                            set -euo pipefail
                                                            source shared/resume-workspace.sh

                                                            PUBLISH_EXIT=0
                                                            "$SHARED/publish-stage.sh" "$(cat /tmp/stage-base-sha.txt)" "$STAGE_REPORT" \
                                                                > /tmp/publish-output.txt || PUBLISH_EXIT=$?
                                                            cat /tmp/publish-output.txt >> "$STAGE_REPORT"
                                                            exit $PUBLISH_EXIT
                                                        ''')
                                                    }
                                                }
                                            }
                                        }
                                    } finally {
                                        // Collect reports and save as build description before the pod is released.
                                        // collect-stage-reports.sh also runs notify-pr-discord.js on each stage report.
                                        // If saving fails, log the error without hiding the original failure.
                                        try {
                                            sh 'shared/collect-stage-reports.sh /tmp/prompt-output.txt'
                                            def output = sh(script: 'cat /tmp/prompt-output.txt 2>/dev/null || true', returnStdout: true).trim()
                                            if (output) currentBuild.description = output
                                        } catch (saveErr) {
                                            echo "Warning: failed to save build reports: ${saveErr.message}"
                                        }
                                    }

                                    // Check transcript after description is saved, so a failure here doesn't lose the log.
                                    if (isInteractiveWorker) {
                                        sh '''
                                            TRANSCRIPT_PATH=$(cat /tmp/claude-transcript-path.txt 2>/dev/null || echo "")
                                            python3 shared/check-run-errors.py --transcript "$TRANSCRIPT_PATH" /tmp/prompt-output.txt
                                        '''
                                    }
                                    if (workerExit != 0) {
                                        error("worker job failed with exit code ${workerExit}")
                                    }

                                    def hasErrors = sh(
                                        script: 'python3 shared/check-run-errors.py /tmp/prompt-output.txt',
                                        returnStatus: true
                                    ) == 1
                                    if (hasErrors) currentBuild.result = 'FAILURE'
                                }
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

    } catch (org.jenkinsci.plugins.workflow.steps.FlowInterruptedException e) {
        // Aborted or timed out: mark as ABORTED, preserve any reports already saved, and
        // still send the failure email. Don't add a structured error because failed-runs.py
        // reports aborted runs separately.
        currentBuild.result = 'ABORTED'
        throw e
    } catch (err) {
        currentBuild.result = 'FAILURE'
        // If the pod was lost before the inner finally could save the description, set a
        // fallback from fixed strings only (no exception text, which may contain tokens).
        if (!currentBuild.description) {
            def stageNumStr = params.STAGE_NUM ?: '1'
            currentBuild.description = "{\"status\":\"failure\",\"stage_num\":${stageNumStr},\"errors\":[{\"step\":\"${currentStep}\",\"kind\":\"job_failed\",\"retried\":false}]}"
        }
        throw err
    } finally {
        if (currentBuild.result in ['FAILURE', 'ABORTED']) {
            notifyFailure()
        }
    }
}
