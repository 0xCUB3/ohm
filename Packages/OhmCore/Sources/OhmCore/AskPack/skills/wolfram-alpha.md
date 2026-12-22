Query Wolfram Alpha directly by URL and extract result pod alt text cleanly.

# Skill: Wolfram Alpha (`wolframalpha.com`)
- Open queries directly via `https://www.wolframalpha.com/input?i=<url-encoded-query>` instead of typing in the homepage search box.
- Wait for result pods to render, then call `browser_read` — pod answers render in `<img alt>` values that `browser_read` extracts directly.
- Pod buttons (`More`, `Exact form`, `Approximate form`) change the page, so click them in a `browser_copy`.
