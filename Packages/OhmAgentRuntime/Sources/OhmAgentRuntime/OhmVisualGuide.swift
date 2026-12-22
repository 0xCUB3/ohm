/// What a model is told about drawing in Ohm's chat. `OrbitAskVisualKind` in
/// the app reads the fences, and `AskVisuals/visual.js` the attributes.
public enum OhmVisualGuide {
    // MARK: - Static Variables

    public static let text = """
        Visuals: when a picture explains better than words, put it in one of these fences without announcing it. \
        Never draw ASCII charts. \
        (1) `ohm-chart`, native, JSON: `{"type":"line|bar|area|point|pie","title":"...","unit":"...","stacked":false,\
        "series":[{"name":"...","data":[{"x":"...","y":1}]}]}`. \
        (2) `mermaid`: flowchart, sequenceDiagram, stateDiagram-v2, classDiagram, erDiagram, pie or timeline. \
        (3) `ohm-visual title="..." height=320` (your best guess in px), then self-contained HTML/CSS/SVG. It lies \
        straight on the chat, 320 to 700 px wide: no outer card, background, page padding, fixed width or vh. Text, \
        headings, tables, buttons and inputs already match the chat; for color use `--fg`, `--muted`, `--surface`, \
        `--border`, `--accent`, `--accent-fg`, `--good`, `--warn`, `--bad`, `--chart-1` to `--chart-6`. No \
        JavaScript or remote URLs; use what is built in. Tables with a `<thead>` sort. `data-tip="..."` shows on hover. \
        `<input data-filter="#id">` filters a table or list. `<button data-show="#id">` switches between panels. \
        Named inputs drive `<span data-value="pay*12*years" data-format="currency:USD|percent|compact|2">`, \
        `data-set="--w: pay/10"` (a CSS variable) and `<svg data-plot="a*sin(x); x^2" data-x="0,10" data-names="Wave; Square">`. \
        `<figure data-map='{"countries":{"France":3},"places":[{"name":"Paris","lat":48.9,"lon":2.4}],"route":true}'>` \
        draws a world map. `<button data-ask="Redo with {pay}">` offers a follow-up. Math is MathML. Only make something \
        look pressable if it is one of these or an `<a href>`; link a video's times to its page with `&t=1501s`.
        """
}
