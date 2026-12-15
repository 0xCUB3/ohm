import Foundation
import OhmCore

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
            root =
                root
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

    /// Writes `value`, with any credential its strings hold, such as an API token, a bearer header, a private key
    /// or a typed password, replaced by `[REDACTED]`, so none sits on disk in plain text.
    func write(_ value: Value) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let encoded = try? encoder.encode(value), let data = SecretRedactor.redactStrings(inJSON: encoded)
        else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
