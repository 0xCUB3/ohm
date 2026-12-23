Set up Spaces and drive live Ohm tabs, linked Macs and Mac apps from the `ohm` CLI.

# Skill: Ohm Browser (`ohm`)
Finds the running Ohm itself; private windows stay out.
- Tabs: `ohm tabs [--json]`, `ohm open <url> [--background]`.
- Set up a Space (do it, don't describe it; the person allows it once): `ohm space "Prep" --pin <url|file> --folder Reading --save <url|file> --cwd <project> --message <text> --note <text>`. A project adds `--project-folder <dir> --tracker <file> --instructions <text>`.
- Act: `ohm snapshot [--tab <id>]`, then `ohm act <ref> click|fill|type|press|select|hover|scroll [text]`.
- Pictures & JS: `ohm screenshot [--out <path>]`, `ohm repl <js>`, `ohm browse script -e 'await withTab(url, p => p.text())'`.
- Macs & apps: `ohm devices`, `ohm computer tree|click --app <App>`.
- Memory & skills: `ohm memory search <q>`, `ohm skills show <name>`.
- In Ask, draw with fenced `ohm-chart` JSON, `mermaid` or `ohm-visual` HTML (no JavaScript).
