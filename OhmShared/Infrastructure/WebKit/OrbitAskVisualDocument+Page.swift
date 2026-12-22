import CryptoKit
import Foundation

extension OrbitAskVisualDocument {
    // MARK: - Actions - Page file

    /// `block` as an HTML file for a tab, which shows it as the chat does and
    /// follows the page's light and dark. The file carries the visual as text
    /// for Ohm's script to clean, and its policy allows no request and, by
    /// hash, no other script.
    static func page(
        for block: OrbitAskVisualBlock, light: OrbitAskVisualTheme, dark: OrbitAskVisualTheme
    ) throws -> Data {
        var request: [String: Any] = [
            "source": block.source, "kind": block.kind == .html ? "html" : block.kind.name, "full": true,
            "light": theme(light), "dark": theme(dark),
        ]
        if block.drawsMap { request["map"] = resource("world", "json") }
        // A closing tag in the visual's text would end the element that holds it.
        let text = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            .replacingOccurrences(of: "<", with: #"\u003c"#)
        let script = block.drawsDiagram ? layoutScript + "\n" + script : script
        let hash = Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
        let title = block.displayTitle.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return Data(
            html(
                policy: policy(script: "'sha256-\(hash)'"), title: title,
                rest: #"<script type="application/json" id="ohm-page">\#(text)</script><script>\#(script)</script>"#
            ).utf8)
    }
}
