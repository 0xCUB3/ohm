---
title: Let coding agents use Ohm
description: Let coding agents on your Mac read and act on your tabs with the ohm command or its Model Context Protocol server.
slug: /coding-agents
keywords: [agents, AI, MCP, Model Context Protocol, coding agents, Claude Code, Codex, automation, command line, ohm]
---

# Let coding agents use Ohm

On Mac, coding agents you run, such as Claude Code or Codex, can use Ohm as their browser: list and open tabs, read pages, click and type, take screenshots, and read a page's console and network requests. They use the `ohm` command, and they work in your Spaces with the sites you're already signed in to.

The command works while Ohm is open. **Settings > Advanced > Use Ohm from the command line** is on until you turn it off, and turning it off disconnects every agent at once.

## Connect an agent

Ohm links the command at `~/.local/bin/ohm`. If your terminal can't find it, add `~/.local/bin` to your `PATH`.

- In **Settings > Advanced**, choose **Install or Update Skills** to teach the agents Ohm finds on your Mac how to use the command.
- For an agent that speaks the Model Context Protocol, run `ohm connect --install` with `claude`, `codex`, `cursor` or `opencode`. For any other, set it to run `ohm mcp`.

Run `ohm --help` for every command, and `ohm doctor` when an agent can't connect.

## What Ohm asks you

**Agent permissions** in **Settings > Ask** applies to these agents too:

- **Read only**: they read pages and never click, type or change anything.
- **Ask**: they read and browse freely, and Ohm asks before they submit, sign in, send, delete, upload, download, run a script or buy.
- **Full Access**: they work on their own, and Ohm still asks before a payment.

When Ohm asks, it names what the agent wants to do and the site. Choose **Don't Allow** or **Allow**. For something that can be undone, you can also choose to always allow it on that site. **Manage Trusted Sites…** in **Settings > Ask** lists those sites.

To stop them, choose **Ohm > Stop Command Line Agents** or press **Option-Command-Period**, or click **Stop** when Ohm says one is using your page. That ends what they are doing and refuses anything more until you choose **Ohm > Let Command Line Agents Continue** or open Ohm again.

## What agents can reach

- The tabs of your unlocked Spaces. A locked Space, its name and its tabs stay out of reach until you unlock it.
- Never a private window. Agents don't see its tabs and can't open one.
- Only web pages, never Ohm's own pages, such as Settings.
- Not your passwords. An agent can ask Ohm to sign in to a website with what you let agents use: a password and its code, a passkey, or an account such as Google. Ohm does it and tells the agent only whether it worked. When a site sends you a code or asks something only you can answer, Ohm asks you. Ohm's own password suggestions open only for your clicks and keys.
- Other apps only while **Settings > Advanced > Let command line agents use other apps** is on.

Any program that runs as you on your Mac can run the command. Use agents you trust, and turn the command line off when you don't need it.
