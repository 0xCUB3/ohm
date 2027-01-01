import Foundation

/// What a passkey signs about the page that asked, written byte for byte as WebAuthn's "Serialization" and "Limited
/// Verification Algorithm" have it. A site may compare the bytes instead of parsing them, so the keys keep the
/// specification's order, which `JSONEncoder` doesn't promise.
struct WebAuthnClientData {
    // MARK: - Variables

    let type: String
    let challenge: Data
    let origin: String
    /// The origin of the page around a frame from another site, or nil for the page itself.
    var topOrigin: String? = nil

    var json: Data {
        var text = "{\"type\":\(Self.literal(type)),\"challenge\":\(Self.literal(VaultBase64URL.encode(challenge)))"
        text += ",\"origin\":\(Self.literal(origin)),\"crossOrigin\":\(topOrigin != nil)"
        if let topOrigin { text += ",\"topOrigin\":\(Self.literal(topOrigin))" }
        return Data((text + "}").utf8)
    }

    // MARK: - Actions - Encoding

    /// `value` as the specification's `CCDToString` writes it.
    private static func literal(_ value: String) -> String {
        var text = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": text += "\\\""
            case "\\": text += "\\\\"
            case "\u{0}"..<"\u{20}": text += "\\u" + String(format: "%04x", scalar.value)
            default: text.unicodeScalars.append(scalar)
            }
        }
        return text + "\""
    }
}
