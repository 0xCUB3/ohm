Read channels and threads using accessibility refs; gate message sends.

# Skill: Slack (`app.slack.com`)
- Channels and DMs are `treeitem` refs in the sidebar; `browser_read` gives clean message text from the virtualized list.
- Search older messages in a `browser_copy`, with modifiers (`in:#channel`, `from:@name`, `after:2026-01-01`, `has:link`).
- Require explicit approval before posting or sending DMs.
