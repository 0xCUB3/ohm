import Foundation
import OhmCore
import Synchronization

/// A JSON file of Ohm's device-local state, such as Ask threads or paired
/// devices, under the product's Application Support folder. It is never
/// synced, and nothing touches the disk until the first read or write.
struct OhmLocalArchive<Value: Codable & Sendable>: Sendable {
    let url: URL

    /// The same place in the caches folder, for what can be had again.
    var cachesURL: URL {
        URL(filePath: url.path().replacing(URL.applicationSupportDirectory.path(), with: URL.cachesDirectory.path()))
    }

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

    /// What is saved, with every write asked for before it done.
    func read() -> Value? {
        flush()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? OhmLocalArchiveQueue.decoder.decode(Value.self, from: data)
    }

    /// Writes `value`, with any credential its strings hold, such as an API token, a bearer header, a private key
    /// or a typed password, replaced by `[REDACTED]`, so none sits on disk in plain text.
    func write(_ value: Value) {
        OhmLocalArchiveQueue.queue.sync { save(value) }
    }

    /// Writes `value` while the app goes on, unless a newer one is asked for first.
    func writeSoon(_ value: Value) {
        let turn = OhmLocalArchiveQueue.latest.withLock { latest in
            latest[url, default: 0] += 1
            return latest[url]
        }
        OhmLocalArchiveQueue.queue.async {
            guard OhmLocalArchiveQueue.latest.withLock({ $0[url] }) == turn else { return }
            save(value)
        }
    }

    /// Waits until everything asked for so far is written, as the app quits.
    func flush() { OhmLocalArchiveQueue.queue.sync {} }

    private func save(_ value: Value) {
        guard let encoded = try? OhmLocalArchiveQueue.encoder.encode(value),
            let data = SecretRedactor.redactStrings(inJSON: encoded)
        else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// Where archives are written, one after another, so an older value never lands on a newer one.
private enum OhmLocalArchiveQueue {
    static let queue = DispatchQueue(label: "ohm.local-archive", qos: .userInitiated)
    nonisolated(unsafe) static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    nonisolated(unsafe) static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    /// How often each file was asked for, which tells the newest value.
    static let latest = Mutex<[URL: Int]>([:])
}
