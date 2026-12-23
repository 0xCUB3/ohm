import CryptoKit
import Foundation
import OhmCore

extension OrbitAskVisualDocument {
    // MARK: - Actions - Page file

    /// `block` as an HTML file for a tab, which shows it as the chat does and
    /// follows the page's light and dark. The file carries the visual as text
    /// for Ohm's script to clean, and its policy allows no request and, by
    /// hash, no other script.
    static func page(
        for block: OrbitAskVisualBlock, light: OrbitAskVisualTheme, dark: OrbitAskVisualTheme,
        state: OrbitAskVisualState? = nil
    ) throws -> Data {
        let pack = AskPack.current
        var request: [String: Any] = [
            "source": block.source, "kind": block.kind == .html ? "html" : block.kind.name, "full": true,
            "light": theme(light), "dark": theme(dark),
        ]
        if let state {
            request["state"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
        }
        if block.drawsMap { request["map"] = pack[.world] }
        // A closing tag in the visual's text would end the element that holds it.
        let text = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003c"#)
        let script = block.drawsDiagram ? pack[.layout] + "\n" + pack[.script] : pack[.script]
        let hash = Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
        let title = block.displayTitle.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        let body = html(
            policy: policy(script: "'sha256-\(hash)'"), title: title, pack: pack,
            rest: #"<script type="application/json" id="ohm-page">\#(text)</script><script>\#(script)</script>"#
        )
        guard block.source.contains("text/ohm") else { return Data(body.utf8) }
        // A local file has a different origin from the chat. Give the worker
        // its own opaque origin here too, including after the file is moved.
        let embedded = body.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return Data(
            """
            <!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
            <title>\(title)</title><style>iframe{position:fixed;inset:0;width:100%;height:100%;border:0}</style>
            <iframe sandbox="allow-scripts" srcdoc="\(embedded)"></iframe>
            """.utf8)
    }
}
