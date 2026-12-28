Run sandboxed JS on Ohm tabs (`page`, `tabs`, `withTab`, `withTabs`, `snapshot`, `click`, `fill`, `fs`). Helpers:
- `batch(actions, tabID?)`: run `browser_act` steps in order
- `copy(target?, opts?)`: open a disposable hidden copy with sign-ins
- `evaluate(exprOrQuery, opts?)`: preset `query` or JS (`world: "page"` for globals)
- `console(opts?)` / `network(opts?)`: read tab logs and requests
- `inspect(opts?)`: element component, source, styles, bounds, contrast, HTML
- `transcript(opts?)` / `media(opts?)`: captions and video/audio moment + frame
- `menu(opts?)` / `focus(tabID?)`: Ohm commands, downloads, history, saved, or focus tab
- `spaces(opts?)` / `adblock(opts?)`: list or edit Spaces and Ad Blocker rules
- `vault.newPassword(account?, tabID?)`: generate, save, and fill a strong password