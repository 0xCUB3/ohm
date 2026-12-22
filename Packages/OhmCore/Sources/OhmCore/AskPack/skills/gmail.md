Triage threads, read messages, and guard Send/Delete behind approval.

# Skill: Gmail (`mail.google.com`)
- Search by URL in a `browser_copy`: `#search/<encoded query>` with operators (`from:`, `is:unread`, `newer_than:2d`, `has:attachment`).
- Inbox rows are `role="row"` refs; to read a message, open its row in a `browser_copy`, then `browser_read` for sender, time, and body. Opening one marks it read.
- Never Send, Archive All, or Delete Permanently without explicit approval.
- Never store email addresses or message contents in memory automatically.
