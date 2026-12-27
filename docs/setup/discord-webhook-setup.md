# Discord Webhook Setup Guide

This guide walks through the one-time Discord and Jenkins configuration required for pipeline notifications.

---

## Overview

The `shared/notify-pr-discord.js` script sends a Discord message whenever a Jenkins job opens a PR or marks one ready for review. `shared/discord-send.js` sends one when an agent in a Jenkins job needs human input. They require:

1. A Discord webhook URL from your Discord server
2. A Jenkins credential containing the webhook URL

---

## Step 1: Create a Discord Webhook

1. In Discord, open your server and navigate to the channel where you want PR notifications.
2. Click the gear icon next to the channel name to open **Edit Channel**.
3. Go to **Integrations** → **Webhooks** → **New Webhook**.
4. Give the webhook a name (e.g. `minordomo-prs`) and copy the **Webhook URL**.

---

## Step 2: Add a Jenkins Credential

In your Jenkins instance, create a **Secret text** credential:

| Credential ID         | Value                  |
|-----------------------|------------------------|
| `discord-webhook-url` | The Discord webhook URL |

**How to add:**
1. Go to **Jenkins** → **Manage Jenkins** → **Credentials** → **(global)** → **Add Credentials**.
2. Set **Kind** to `Secret text`.
3. Enter the credential ID exactly as `discord-webhook-url`.
4. Paste the webhook URL and save.

---

## Notes

- If the `discord-webhook-url` credential does not exist, Jenkins will fail to inject it and the build will fail. The credential must be created before deploying the Jenkinsfile changes that bind it.
- The notification scripts never fail a build — a Discord delivery failure will not break builds.
- PR notifications cover feature→main PRs, and planning spec PRs when `planning_mode` is `jenkins`. Cloud planning sessions don't send Discord messages. A feature→main PR sends one message when it is opened as a draft and another when it is ready for review.
