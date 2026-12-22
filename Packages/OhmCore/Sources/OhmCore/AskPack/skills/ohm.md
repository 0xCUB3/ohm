Drive live Ohm browser tabs, snapshots, actions, REPL, screenshots, linked Macs, and Mac apps from the `ohm` CLI.

# Skill: Ohm Browser (`ohm`)
Drive live Ohm tabs (auto-discovers local socket; Private Spaces excluded):
- Tabs: `ohm tabs [--json]`, `ohm open <url> [--background]`.
- Act: `ohm snapshot [--tab <id>]`, then `ohm act <ref> click|fill|type|press|select|hover|scroll [text]`.
- Visual & JS: `ohm screenshot [--out <path>]`, `ohm repl <js>`, `ohm browse script -e 'await withTab(url, p => p.text())'`.
- Devices & Mac apps: `ohm devices`, `ohm computer tree|click --app <App>`.
- Memory & skills: `ohm memory search <q>`, `ohm skills show <name>`.
- Visuals in Ohm Ask: fenced `ohm-chart` JSON (`{"type":"line|bar|area|point|pie","title":"...","data":[{"x":"...","y":1}]}`), `mermaid`, or `ohm-visual` HTML/CSS/SVG (no JavaScript, external URLs, or servers).
