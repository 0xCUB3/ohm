Extract posts and full threads from status pages without posting or engaging.

# Skill: X / Twitter (`x.com`)
- Threads: `browser_read` the `/status/<id>` page; the author's consecutive self-replies under the focal post are the thread.
- Posts are `article[data-testid="tweet"]`, text `[data-testid="tweetText"]`, time `time[datetime]`.
- Timelines are virtualized: scroll a `browser_copy` in steps and dedupe by status ID.
- Strip `s`, `t`, and `ref_src`. Logged-out views truncate replies; say so instead of guessing.
- Never Post, Reply, Repost, Like, Follow, or DM without explicit user intent.
