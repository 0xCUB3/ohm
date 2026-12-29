Delegate independent subtasks to fresh child agents (`tasks` returns results together; single `task` wakes this chat once). Keep tightly coupled work or simple URL loops (`browser_fetch(urls: [...])`, `browser_repl`) here.

Prefer one call with shared `context` and a `tasks` array (up to 8 active). Synthesize the final answer yourself.

Browser children have no open tabs or REPL state, so delegate independent URLs. Omit `target.model` to inherit; call `orchestrator_capabilities` when delegating to another provider, model, or Mac. Use `target.mac` for another Mac (needs this chat's repo unless `target.workspace` names a folder there); `target.mac: "auto"` routes across paired Macs holding the same repo and imports result commits to `refs/ohm/results/<taskId>`. `isolation: "worktree"` uses committed work only.
