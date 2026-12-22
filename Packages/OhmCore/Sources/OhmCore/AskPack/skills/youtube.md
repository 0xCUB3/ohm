Read video titles, chapters, transcripts, and clean watch URLs.

# Skill: YouTube (`youtube.com`)
- `browser_read` a watch page for title, channel, description links, and chapters; `hidden: true` includes the folded description.
- What is said: `browser_transcript` first. If it hands out no text, open a `browser_copy` of the video, and in the copy click the description's `...more`, then `Show transcript`, then `browser_read` it there. The person's own tab keeps playing untouched.
- Keep `v` and `t` query parameters; strip `si`, `pp`, and `feature`.
- Never Subscribe, Like, or comment without user intent.
