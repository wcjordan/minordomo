#!/usr/bin/env node
'use strict';

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const webhookUrl = process.env.DISCORD_WEBHOOK_URL;
if (webhookUrl === undefined) {
  process.stderr.write('WARNING: DISCORD_WEBHOOK_URL env var is not set; skipping Discord notification\n');
  process.exit(0);
}
if (webhookUrl === '') {
  process.stderr.write('WARNING: DISCORD_WEBHOOK_URL is set but empty — ensure the discord-webhook-url Jenkins credential has a valid value\n');
  process.exit(0);
}
const validPrefixes = ['https://discord.com/api/webhooks/', 'https://discordapp.com/api/webhooks/'];
if (!validPrefixes.some(p => webhookUrl.startsWith(p))) {
  const preview = webhookUrl.slice(0, 30);
  process.stderr.write(`WARNING: DISCORD_WEBHOOK_URL does not look like a Discord webhook URL (starts with: "${preview}"); skipping Discord notification\n`);
  process.exit(0);
}

const logPath = process.argv[2];
if (!logPath) {
  process.stderr.write('WARNING: No run-log path provided; skipping Discord notification\n');
  process.exit(0);
}

let content;
try {
  content = fs.readFileSync(logPath, 'utf8');
} catch (e) {
  process.stderr.write(`WARNING: Could not read run-log file ${logPath}: ${e.message}\n`);
  process.exit(0);
}

// Collect every run-log document in the file. The file may hold several run
// logs (e.g. minordomo-steps concatenates one per stage), so scan all
// ```json code blocks and all single-line JSON objects rather than stopping
// at the first match.
function extractRunLogs(text) {
  const logs = [];
  const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  for (const match of text.matchAll(/```(?:json)?\s*\n([\s\S]*?)```/g)) {
    try {
      const parsed = JSON.parse(match[1]);
      if (isObject(parsed)) logs.push(parsed);
    } catch (e) { /* not JSON; skip */ }
  }
  for (const line of text.split('\n')) {
    const trimmed = line.trim();
    if (!trimmed.startsWith('{')) continue;
    try {
      const parsed = JSON.parse(trimmed);
      if (isObject(parsed)) logs.push(parsed);
    } catch (e) { /* not JSON; skip */ }
  }
  return logs;
}

const runLogs = extractRunLogs(content);
if (runLogs.length === 0) {
  process.stderr.write('WARNING: Could not parse run log JSON; skipping Discord notification\n');
  process.exit(0);
}

// Set dedupes a URL that appears in more than one place (e.g. a code block
// that is also echoed as a compact line).
const prUrlSet = new Set();
// PRs that were opened earlier as drafts and are now ready for review.
const readyUrlSet = new Set();
for (const runLog of runLogs) {
  if (!Array.isArray(runLog.steps)) continue;
  for (const step of runLog.steps) {
    if (!step || typeof step !== 'object') continue;
    if (typeof step.pr_url === 'string' && step.pr_url) {
      prUrlSet.add(step.pr_url);
    }
    if (Array.isArray(step.pr_urls)) {
      for (const url of step.pr_urls) {
        if (typeof url === 'string' && url) prUrlSet.add(url);
      }
    }
    if (Array.isArray(step.ready_pr_urls)) {
      for (const url of step.ready_pr_urls) {
        if (typeof url === 'string' && url) readyUrlSet.add(url);
      }
    }
  }
}
const messages = [
  ...[...prUrlSet].map((url) => `New PR opened: ${url}`),
  ...[...readyUrlSet].map((url) => `PR ready for review: ${url}`),
];

if (messages.length === 0) {
  process.exit(0);
}

const discordSendScript = process.env.DISCORD_SEND_SCRIPT || path.join(__dirname, 'discord-send.js');

for (const message of messages) {
  const result = spawnSync('node', [discordSendScript, message], { stdio: 'inherit' });
  if (result.error) {
    process.stderr.write(`WARNING: Failed to spawn discord-send.js for "${message}": ${result.error.message}\n`);
  }
}

process.exit(0);
