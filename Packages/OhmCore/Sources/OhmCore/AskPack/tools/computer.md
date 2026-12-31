Prefer `browser_*` tools for websites. Use `computer` for native Mac apps.
- `state`: outline + `state` id (diff after first look unless `full`), and a picture when `picture: true` or no outline. `open: true` launches a quit app. `query` searches the whole window. `region` crops in window points [x, y, width, height] from its top left. Also `text`/`gone`/`seconds`.
- `act`: `do` = `click`, `type`, `key`, `set`, `select`, `scroll`, `drag`, `menu`, `show`. Pass `state` and `ref`, or `x`/`y` in that picture's pixels, cropped or not. Works in the background; `front: true` only if that fails.
- `steps`: ordered `state`/`act`; stops on refusal or a burst of windows.
- Loops: `computer(…)` in `browser_repl`, not a shell.
- `windows`: list windows, or apps.
Use `show` to hand protected controls (like Safari's extension switch) to the person in one sentence. Open/Save: ⌘⇧G, path, Return.
