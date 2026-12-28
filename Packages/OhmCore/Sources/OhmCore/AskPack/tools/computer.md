Prefer `browser_*` tools for websites. Use `computer` for native Mac apps.
- `state`: returns outline + `state` id (diff after first look unless `full`), and a picture when `picture: true` or no outline. Never launches a quit app unless `open: true` is passed (reply says "opened"). Options: `query`, `region`, `text`/`gone`/`seconds`.
- `act`: `do` = `click`, `type`, `key`, `set`, `select`, `scroll`, `drag`, `menu`, `show`. Pass `state` id and `ref` or picture `x`/`y`. AX first, then background events; `front: true` only when approved.
- `steps`: ordered list of `state`/`act` (pictures allowed); stops on refusal/change with fresh state.
- To repeat or loop, call `computer(action, opts)` in `browser_repl`, never a shell script around `ohm`.
- `windows`: list windows (or apps if no app given).
Use `show` to hand protected controls (like Safari's extension switch) to the person in one sentence. Open/Save: ⌘⇧G, path, Return.
