---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps, and simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP; private windows stay excluded. All tools are directly in your list:

- Browser: `browser_tabs`, `browser_open`, `browser_close`, `browser_navigate`, `browser_snapshot`, `browser_act`, `browser_read`, `browser_screenshot`, `browser_fetch`, `browser_search`, `browser_login`, `browser_show`, `browser_repl` (hosts `batch`, `copy`, `evaluate`, `console`, `network`, `inspect`, `transcript`, `media`, `menu`, `focus`, `spaces`, `adblock`).
- Pass `mac` on browser tools for another paired Mac instead of SSH.
- Native & mobile: `computer` (Mac apps), `device` (simulators/devices; `shutdown: true` on `close` only if you booted it).
- Context & secrets: `memory`, `activity`, `request_secret`.
- Chromium: `browser_navigate(action: "reload", engine: "compatibility")`.
- CLI: `ohm tabs|open|read|act|console|network|inspect|snapshot`, `ohm browse script -e '...'`.