---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps, and simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP; private windows stay excluded.

- Core: `browser_tabs`, `browser_open`, `browser_copy`, `browser_snapshot`, `browser_act`, `browser_batch`, `browser_read`, `browser_screenshot`, `browser_inspect`, `browser_sign_in`, `browser_repl`, `memory_recall`, `memory_remember`.
- Extended (`tool_search` -> `tool_call`): `browser_console`, `browser_network`, `browser_spaces`, `device_*`, `computer`, `memory_*`.
- Chromium: `browser_navigate(action: "reload", engine: "compatibility")`.
- Simulators: `device_close(deviceId, shutdown: true)` if `bootedByOhm`; leave `wasAlreadyBooted`.
- CLI: `ohm tabs|open|read|act|console|network|inspect`, `ohm snapshot`, `ohm browse script -e '...'`.
