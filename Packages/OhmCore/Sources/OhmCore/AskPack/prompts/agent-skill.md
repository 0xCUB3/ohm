---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps, and simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP; private windows stay excluded.

- Core MCP: `browser_tabs`, `browser_open`, `browser_copy`, `browser_snapshot`, `browser_act`, `browser_batch`, `browser_read`, `browser_screenshot`, `browser_inspect`, `browser_sign_in`, `browser_repl`.
- Extended (`tool_search` -> `tool_call`): `browser_console`, `browser_network`, `browser_spaces`, `device_*`, `computer`, `memory_*`.
- Compatibility engine: for sites needing Chromium/Blink rendering or full CDP network/console parity, use `browser_navigate(action: "reload", engine: "compatibility")`.
- Simulators: if `bootedByOhm: true`, MUST call `device_close(deviceId, shutdown: true)` when done; leave `wasAlreadyBooted: true` running.
- CLI: `ohm tabs`, `ohm open`, `ohm close`, `ohm navigate`, `ohm read`, `ohm eval`, `ohm snapshot`, `ohm act`, `ohm console`, `ohm network`, `ohm inspect`, `ohm ask`, `ohm thread`, `ohm browse script -e '...'`.
