---
name: ohm
description: Browse and automate web pages in the user's running Ohm browser, and use other Mac apps, with the `ohm` command. Set up Ohm Spaces with pinned sites, files, a project chat and notes. Use for signed-in sites, reading several pages at once, or filling forms.
---

# Skill: Ohm Browser (`ohm`)
Finds the running Ohm itself; private windows stay out.
- Tabs: `ohm tabs [--json]`, `ohm open <url> [--background]`.
- Set up a Space (do it, don't describe it; the person allows it once): `ohm space "Prep" --pin <url|file> --folder Reading --save <url|file> --cwd <project> --message <text> --note <text>`. A project adds `--project-folder <dir> --tracker <file> --instructions <text>`.
- Act: `ohm snapshot [--tab <id>]`, then `ohm act <ref> click|fill|type|press|select|hover|scroll [text]`.
- Signed out? `ohm sign-in [--tab <id>] [--account <name>]` uses what the person saved and let agents use. It shows no password.
- Pictures & JS: `ohm screenshot [--out <path>]`, `ohm repl <js>`, `ohm browse script -e 'await withTab(url, p => p.text())'`.
- Macs & apps: `ohm devices`, `ohm computer tree|click --app <App>`.
- Memory: `ohm memory search <q>`.
- In Ask, draw with fenced `ohm-chart` JSON, `mermaid` or `ohm-visual` HTML (no JavaScript).
