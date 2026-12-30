---
name: ohm
description: Browse and automate Ohm Browser, Spaces, Mac apps and simulators via MCP or the ohm CLI.
---

Prefer Ohm MCP. Private windows are off limits. `mac` selects a paired Mac.

- Start with `browser_tabs`, `browser_open`, `browser_snapshot`, `browser_act`, `browser_read`, `browser_fetch`, `browser_search` or `browser_repl`.
- At sign-in, call `browser_login` without `id` first. Pick the matching account and call once with its `id`. Ohm handles saved passwords, TOTP and passkeys. Never retry a rejected password. Only use `browser_show(reason)` and stop if no login fits or a CAPTCHA, device code or passkey prompt needs the person.
- Discover more with `tool_search` and `tool_call`.
- For Chromium, use `browser_navigate(action:"reload",engine:"compatibility")`.
- Try `ohm snapshot` or `ohm browse script -e '...'`.
