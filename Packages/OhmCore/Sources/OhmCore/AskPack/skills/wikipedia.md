Read article sections and structured infobox facts with citations stripped.

# Skill: Wikipedia (`wikipedia.org`)
- Facts: `browser_snapshot(selector: "table.infobox")`; a section: `browser_read` the `#Section_name` URL.
- Short summary JSON: `/api/rest_v1/page/summary/<Title>` on the same language host.
- Strip footnote markers (`[12]`), name the source section, and check `Last edited` before calling a fact current.
- Never edit articles or talk pages.
