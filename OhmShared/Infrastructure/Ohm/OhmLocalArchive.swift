import Foundation

/// A JSON file of Ohm's device-local state, such as Ask threads or paired
/// devices, under the product's Application Support folder. It is never
/// synced, and nothing touches the disk until the first read or write.
struct OhmLocalArchive<Value: Codable & Sendable>: Sendable {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    init(_ components: String...) {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        var root = base.appending(path: ProductIdentity.storageDirectoryName, directoryHint: .isDirectory)
        let launch = BrowserLaunchEnvironment.current
        if launch.requiresIsolation {
            let id = launch.persistentIsolationID ?? "ephemeral-\(ProcessInfo.processInfo.processIdentifier)"
            root = root
                .appending(path: "Isolated", directoryHint: .isDirectory)
                .appending(path: id, directoryHint: .isDirectory)
        }
        let target = components.reduce(root) { $0.appending(path: $1) }
        if launch.requiresIsolation && launch.resetsSession {
            try? FileManager.default.removeItem(at: target)
        }
        url = target
    }

    func read() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Value.self, from: data)
    }

    /// Writes `value`, with any credential its text holds, such as an API
    /// token, a bearer header, a private key or a sudo password, replaced by
    /// `[REDACTED]`, so none sits on disk in plain text.
    func write(_ value: Value) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(OhmSecretScrubber.scrub(String(decoding: data, as: UTF8.self)).utf8).write(to: url, options: .atomic)
    }
}

/// Finds credentials that are unmistakable in text, the kind a transcript
/// picks up from a terminal or a page, and redacts them. Every pattern stops
/// at a quote or backslash, so redacting JSON text keeps it valid JSON.
enum OhmSecretScrubber {
    static let redacted = "[REDACTED]"

    private static let patterns: [(NSRegularExpression, String)] = [
        // PEM private keys, whole, their JSON-escaped line breaks included.
        (#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[A-Za-z0-9+/=:,\s\\-]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#, redacted),
        // GitHub, Anthropic, OpenAI, Slack and AWS tokens.
        (#"\b(?:gh[pousr]|github_pat)_[A-Za-z0-9_]{20,}"#, redacted),
        (#"\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{20,}"#, redacted),
        (#"\bxox[abposr]-[A-Za-z0-9-]{10,}"#, redacted),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, redacted),
        // Bearer and Basic authorization values.
        (#"\b(Bearer|Basic)[ \t]+(?=[A-Za-z0-9._~+/=-]*[0-9])[A-Za-z0-9._~+/=-]{16,}"#, "$1 \(redacted)"),
        // What follows a sudo password prompt, and a password echoed into `sudo -S`.
        (#"(\[sudo\] password for [^:"\\]{1,64}:)[ \t]*[^"\\\s][^"\\]*"#, "$1 \(redacted)"),
        (#"(?i)\becho[ \t]+(?:'[^'"\\]*'|[^\s'"\\|]+)([ \t]*\|[ \t]*sudo[ \t]+-S)"#, "echo \(redacted)$1"),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// `text` with every credential the patterns find redacted.
    static func scrub(_ text: String) -> String {
        patterns.reduce(text) { text, entry in
            entry.0.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text), withTemplate: entry.1)
        }
    }
}
