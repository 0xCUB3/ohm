Read pages, toggles, and database views; wait for async hydration.

# Skill: Notion (`notion.so`, `notion.site`)
- Blocks hydrate after load: snapshot or retry `browser_read` if content is still loading.
- Collapsed toggles load their children when expanded; expand the needed toggle refs in a `browser_copy`.
- Databases are virtualized: in a `browser_copy`, use a view's filters rather than scrolling for rows. Changing a shared view changes it for everyone, so don't save it.
- Gate edits, sharing, and comments behind user intent.
