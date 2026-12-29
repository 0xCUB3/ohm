---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps, and simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP; private windows excluded.

- Eager: `browser_tabs`, `browser_open`, `browser_snapshot`, `browser_act`, `browser_read`, `browser_fetch`, `browser_search`, `browser_repl` (`batch`, `copy`, `evaluate`, `console`, `network`, `inspect`, `transcript`, `media`, `menu`, `focus`, `spaces`, `adblock`). `mac` picks a paired Mac.
- More (`tool_search`/`tool_call`): `browser_close`, `browser_navigate`, `browser_screenshot`, `browser_login`, `browser_show`, `computer`, `device`, `memory`, `activity`, `request_secret`.
- Chromium: `browser_navigate(action:"reload",engine:"compatibility")`.
- CLI: `ohm tabs|open|read|act`, `ohm snapshot`, `ohm browse script -e '...'`.
