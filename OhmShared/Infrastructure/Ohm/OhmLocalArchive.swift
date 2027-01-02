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

    /// What is saved, waiting only when this file has a queued write.
    func read() -> Value? {
        if OhmLocalArchiveQueue.hasPending(url) { flush() }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? OhmLocalArchiveQueue.decoder.decode(Value.self, from: data)
    }

    /// What is saved as `read()` answers it, for a caller that must tell a file that isn't there from one that can't be
    /// read.
    func load() throws -> Value? {
        if OhmLocalArchiveQueue.hasPending(url) { flush() }
        do {
            return try OhmLocalArchiveQueue.decoder.decode(Value.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// Writes `value`, with any credential its strings hold replaced by `[REDACTED]`.
    func write(_ value: Value) {
        OhmLocalArchiveQueue.cancelPendingWrite(for: url)
        OhmLocalArchiveQueue.queue.sync {
            let turn = OhmLocalArchiveQueue.nextTurn(for: url)
            try? save(value)
            OhmLocalArchiveQueue.markCompleted(url, turn: turn)
        }
    }

    /// Writes `value` as `write(_:)` does, for a caller that must know whether it is on the disk.
    func commit(_ value: Value) throws {
        OhmLocalArchiveQueue.cancelPendingWrite(for: url)
        try OhmLocalArchiveQueue.queue.sync {
            let turn = OhmLocalArchiveQueue.nextTurn(for: url)
            defer { OhmLocalArchiveQueue.markCompleted(url, turn: turn) }
            try save(value)
        }
    }

    /// Writes `value` shortly, in place of any that still waits for this file. `read()` and `flush()` don't wait.
    func writeSoon(_ value: Value) {
        let turn = OhmLocalArchiveQueue.nextTurn(for: url)
        let url = self.url
        OhmLocalArchiveQueue.scheduleWrite(for: url) {
            guard OhmLocalArchiveQueue.isLatest(url, turn: turn) else { return }
            try? save(value)
            OhmLocalArchiveQueue.markCompleted(url, turn: turn)
        }
    }

    /// Removes the saved file after earlier queued writes, cancelling any stale write for it.
    func remove() {
        let turn = OhmLocalArchiveQueue.nextTurn(for: url)
        OhmLocalArchiveQueue.cancelPendingWrite(for: url)
        OhmLocalArchiveQueue.queue.async {
            guard OhmLocalArchiveQueue.isLatest(url, turn: turn) else { return }
            try? FileManager.default.removeItem(at: url)
            OhmLocalArchiveQueue.markCompleted(url, turn: turn)
        }
    }

    /// Waits until everything asked for so far is written.
    func flush() { OhmLocalArchiveQueue.flushPendingWrite(for: url) }

    private func save(_ value: Value) throws {
        let data = OhmLocalArchiveQueue.redactJSONStrings(try OhmLocalArchiveQueue.encoder.encode(value))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

/// Serial queue, shared codecs, and direct JSON string redaction for local archives.
enum OhmLocalArchiveQueue {
    static let queue = DispatchQueue(label: "ohm.local-archive", qos: .userInitiated)
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    /// How long changes to a file gather before they are written.
    private static let writePause: DispatchTimeInterval = .milliseconds(500)
    /// Tracks latest requested and last completed turn per file to drop superseded writes and avoid unneeded flushes.
    static let state = Mutex<(latest: [URL: Int], completed: [URL: Int])>(([:], [:]))
    /// The newest write of each file that waits for its pause to end.
    private static let pendingWrites = Mutex<[URL: @Sendable () -> Void]>([:])

    /// Runs the newest `body` asked for within one pause. A later one takes its place without waiting longer, so
    /// a file that changes all the time is still saved every pause.
    static func scheduleWrite(for url: URL, body: @escaping @Sendable () -> Void) {
        let isWaiting = pendingWrites.withLock { $0.updateValue(body, forKey: url) != nil }
        guard !isWaiting else { return }
        queue.asyncAfter(deadline: .now() + writePause) { takePendingWrite(for: url)?() }
    }

    static func cancelPendingWrite(for url: URL) { _ = takePendingWrite(for: url) }

    static func flushPendingWrite(for url: URL) { queue.sync { takePendingWrite(for: url)?() } }

    /// Writes all that waits, as the app quits or leaves the screen or the Mac sleeps.
    static func flushAllPendingWrites() {
        queue.sync {
            let bodies = pendingWrites.withLock { pending in
                defer { pending.removeAll() }
                return Array(pending.values)
            }
            for body in bodies { body() }
        }
    }

    private static func takePendingWrite(for url: URL) -> (@Sendable () -> Void)? {
        pendingWrites.withLock { $0.removeValue(forKey: url) }
    }

    static func nextTurn(for url: URL) -> Int {
        state.withLock {
            let next = $0.latest[url, default: 0] + 1
            $0.latest[url] = next
            return next
        }
    }

    static func isLatest(_ url: URL, turn: Int) -> Bool {
        state.withLock { $0.latest[url] == turn }
    }

    static func markCompleted(_ url: URL, turn: Int) {
        state.withLock {
            if $0.latest[url] == turn { $0.completed[url] = turn }
        }
    }

    static func hasPending(_ url: URL) -> Bool {
        state.withLock { $0.latest[url, default: 0] != $0.completed[url, default: 0] }
    }

    /// Redacts every JSON string value in place without a `JSONSerialization` round-trip.
    /// Returns the original `Data` untouched when no string changed.
    static func redactJSONStrings(_ data: Data) -> Data {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var out = Data()
            var copyStart = 0
            var i = 0
            while i < count {
                guard bytes[i] == 0x22 else {
                    i += 1
                    continue
                }
                let tokenStart = i
                i += 1
                var hasEscape = false
                while i < count && bytes[i] != 0x22 {
                    if bytes[i] == 0x5C {
                        hasEscape = true
                        i += 2
                    } else {
                        i += 1
                    }
                }
                guard i < count else { break }
                let strEnd = i
                i += 1
                // Skip JSON whitespace; a following ':' marks an object key, which is never redacted.
                var look = i
                while look < count
                    && (bytes[look] == 0x20 || bytes[look] == 0x09 || bytes[look] == 0x0A || bytes[look] == 0x0D)
                {
                    look += 1
                }
                if look < count && bytes[look] == 0x3A { continue }
                let inner = bytes[(tokenStart + 1)..<strEnd]
                guard !inner.isEmpty else { continue }
                let original = hasEscape ? unescapeJSONString(inner) : String(decoding: inner, as: UTF8.self)
                let redacted = SecretRedactor.redact(original)
                guard redacted != original else { continue }
                if out.isEmpty { out.reserveCapacity(count + 64) }
                out.append(contentsOf: bytes[copyStart..<tokenStart])
                appendEscapedJSONString(redacted, to: &out)
                copyStart = i
            }
            guard copyStart > 0 else { return data }
            out.append(contentsOf: bytes[copyStart..<count])
            return out
        }
    }

    private static func unescapeJSONString(_ bytes: UnsafeBufferPointer<UInt8>.SubSequence) -> String {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var i = bytes.startIndex
        while i < bytes.endIndex {
            let b = bytes[i]
            if b != 0x5C || i + 1 >= bytes.endIndex {
                result.append(b)
                i += 1
                continue
            }
            let esc = bytes[i + 1]
            i += 2
            switch esc {
            case 0x22: result.append(0x22)
            case 0x5C: result.append(0x5C)
            case 0x2F: result.append(0x2F)
            case 0x62: result.append(0x08)
            case 0x66: result.append(0x0C)
            case 0x6E: result.append(0x0A)
            case 0x72: result.append(0x0D)
            case 0x74: result.append(0x09)
            case 0x75 where i + 4 <= bytes.endIndex:
                guard let high = parseHex4(bytes, at: i) else { continue }
                i += 4
                let scalar: UnicodeScalar?
                if (0xD800...0xDBFF).contains(high), i + 6 <= bytes.endIndex,
                    bytes[i] == 0x5C, bytes[i + 1] == 0x75, let low = parseHex4(bytes, at: i + 2),
                    (0xDC00...0xDFFF).contains(low)
                {
                    i += 6
                    scalar = UnicodeScalar(0x10000 + ((UInt32(high) - 0xD800) << 10) + (UInt32(low) - 0xDC00))
                } else {
                    scalar = UnicodeScalar(high)
                }
                if let scalar { result.append(contentsOf: String(scalar).utf8) }
            default:
                result.append(esc)
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func parseHex4(_ bytes: UnsafeBufferPointer<UInt8>.SubSequence, at index: Int) -> UInt16? {
        var value: UInt16 = 0
        for offset in 0..<4 {
            let b = bytes[index + offset]
            let digit: UInt16
            if b >= 0x30 && b <= 0x39 {
                digit = UInt16(b - 0x30)
            } else if b >= 0x41 && b <= 0x46 {
                digit = UInt16(b - 0x37)
            } else if b >= 0x61 && b <= 0x66 {
                digit = UInt16(b - 0x57)
            } else {
                return nil
            }
            value = (value << 4) | digit
        }
        return value
    }

    private static func appendEscapedJSONString(_ text: String, to out: inout Data) {
        out.append(0x22)
        for b in text.utf8 {
            switch b {
            case 0x22: out.append(contentsOf: [0x5C, 0x22])
            case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
            case 0x08: out.append(contentsOf: [0x5C, 0x62])
            case 0x0C: out.append(contentsOf: [0x5C, 0x66])
            case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
            case 0x0D: out.append(contentsOf: [0x5C, 0x72])
            case 0x09: out.append(contentsOf: [0x5C, 0x74])
            case 0x00..<0x20:
                out.append(contentsOf: String(format: "\\u%04x", b).utf8)
            default:
                out.append(b)
            }
        }
        out.append(0x22)
    }
}
