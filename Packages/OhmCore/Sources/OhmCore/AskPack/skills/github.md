Inspect PR diffs, issues, commits API, CI checks, and repository files cleanly.

# Skill: GitHub (`github.com`)
- `browser_read` READMEs, issues, and PR conversations; it starts at a `#fragment` such as a README heading or `#L10-L40`.
- PR tabs: `/pull/<n>/commits`, `/checks`, `/files`; append `.diff` or `.patch` to a PR or commit URL for a compact raw diff.
- Commit history API (avoids HTML 429 rate-limits): `https://api.github.com/repos/<owner>/<repo>/commits?author=<user>`.
- Issues query: `/issues?q=is:issue+label:<name>+sort:created-asc`; `/releases/latest` skips pre-releases while `/tags` lists all tags.
- Raw files: `raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>`; code search: `/search?q=<terms>+repo:<owner>/<repo>&type=code`.
- Require explicit approval before Merge, Approve, Close, or posting comments.
