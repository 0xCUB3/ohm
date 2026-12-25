---
name: ohm
description: Browse and automate web pages in the running Ohm browser, manage Spaces, and use Mac apps or simulators via Ohm MCP or `ohm` CLI.
---

# Ohm Browser

Prefer Ohm MCP when connected; private windows stay excluded.

- Core MCP: `browser_tabs`, `browser_open`, `browser_snapshot`, `browser_act`, `browser_batch`, `browser_read`, `browser_screenshot`, `browser_sign_in`, `browser_repl`.
- Extended MCP (`tool_search` -> `tool_call`): `browser_spaces`, `device_*`, `computer`, `memory_*`.
- CLI fallback: `ohm tabs`, `ohm open <url>`, `ohm snapshot`, `ohm act <ref> <op> [text]`, `ohm screenshot [--out <p>]`, `ohm browse script -e 'await withTab(url, p => p.text())'`, `ohm adblock`.
