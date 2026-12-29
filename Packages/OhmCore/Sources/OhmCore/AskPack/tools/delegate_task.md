Delegate independent subtasks to fresh child agents (`tasks` returns results together; single `task` wakes this chat once). Keep tightly coupled work or simple URL loops (`browser_fetch(urls: [...])`, `browser_repl`) here.

Prefer one call with shared `context` and a `tasks` array (up to 8 active). Set `readOnly: true` for read-only lookups. Synthesize the final answer yourself.

Browser children have no open tabs or REPL state, so delegate independent URLs. Omit `target.model` to inherit, or pick an ID from turn context. Use `target.mac` for another Mac (needs this chat's repo unless `target.workspace` names a folder there). `isolation: "worktree"` uses committed work only.
