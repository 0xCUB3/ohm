---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps, and simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP; private windows excluded.

- Browser: `browser_tabs`, `browser_open`, `browser_close`, `browser_navigate`, `browser_snapshot`, `browser_act`, `browser_read`, `browser_screenshot`, `browser_fetch`, `browser_search`, `browser_login`, `browser_show`, `browser_repl` (`batch`, `copy`, `evaluate`, `console`, `network`, `inspect`, `transcript`, `media`, `menu`, `focus`, `spaces`, `adblock`). `mac` picks a paired Mac.
- Native/mobile: `computer`, `device` (`shutdown: true` if booted by you).
- Context: `memory`, `activity`, `request_secret`.
- Chromium: `browser_navigate(action:"reload",engine:"compatibility")`.
- CLI: `ohm tabs|open|read|act`, `ohm snapshot`, `ohm browse script -e '...'`.