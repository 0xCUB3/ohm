Set up Spaces and drive live Ohm browser tabs, snapshots, actions, REPL, screenshots, linked Macs, and Mac apps from the `ohm` CLI.

# Skill: Ohm Browser (`ohm`)
Drive live Ohm tabs (auto-discovers local socket; Private Spaces excluded):
- Tabs: `ohm tabs [--json]`, `ohm open <url> [--background]`.
- Set up a Space, its pinned sites and files, a project chat and a memory note (do it, don't describe it): `ohm space "Interview Prep" --pin <url|file> --folder Reading --save <url|file> --cwd <project> --message <text> --note <text>`. The person allows it once; running it again doubles nothing. `ohm space --help`.
- Act: `ohm snapshot [--tab <id>]`, then `ohm act <ref> click|fill|type|press|select|hover|scroll [text]`.
- Visual & JS: `ohm screenshot [--out <path>]`, `ohm repl <js>`, `ohm browse script -e 'await withTab(url, p => p.text())'`.
- Devices & Mac apps: `ohm devices`, `ohm computer tree|click --app <App>`.
- Memory & skills: `ohm memory search <q>`, `ohm skills show <name>`.
- Visuals in Ohm Ask: fenced `ohm-chart` JSON (`{"type":"line|bar|area|point|pie","title":"...","data":[{"x":"...","y":1}]}`), `mermaid`, or `ohm-visual` HTML/CSS/SVG (no JavaScript, external URLs, or servers).
