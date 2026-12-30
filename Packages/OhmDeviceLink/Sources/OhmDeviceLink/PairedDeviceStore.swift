import Darwin
import Foundation
import OSLog
import OhmCore

/// The devices this one is linked with, in the `paired.json` that `Ohm.app` and `ohmd` both read and write.
///
/// Every change is made to what the file says at that moment, under a lock both programs take, so neither undoes what
/// the other saved. A store belongs to one actor.
public final class PairedDeviceStore {
    // MARK: - Types

    /// What `stat` says of the file, so one that didn't change isn't read again.
    public struct Stamp: Equatable, Sendable {
        private let inode: ino_t
        private let size: off_t
        private let seconds: Int
        private let nanoseconds: Int

        /// Nil when there is no file at `url`.
        public init?(of url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            (inode, size) = (info.st_ino, info.st_size)
            (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
    }

    // MARK: - Static Variables

    private static let logger = Logger(subsystem: "app.ohm.browser", category: "DeviceLink")

    // MARK: - Variables

    public let url: URL
    private var loaded: [LinkedDevice]?
    private var stamp: Stamp?
    /// Why the last read or save failed. Nil once one works again.
    public private(set) var lastError: (any Error)?
    /// The devices as last read or saved. Nothing is read before they are first asked for.
    public var devices: [LinkedDevice] {
        if loaded == nil { reload() }
        return loaded ?? []
    }

    // MARK: - Initializers

    public init(url: URL) { self.url = url }

    // MARK: - Actions - Reading

    /// Reads the file again if it changed. False when it can't be read, and `devices` may then be out of date.
    @discardableResult
    public func reload() -> Bool {
        guard let current = Stamp(of: url) else {
            (loaded, stamp) = ([], nil)
            return true
        }
        if current == stamp && lastError == nil { return true }
        do {
            (loaded, stamp) = (try read(), current)
            lastError = nil
            return true
        } catch {
            fail(error)
            return false
        }
    }

    /// The device whose key has `fingerprint`. Nil when the file can't be read, so an old copy never lets one in.
    public func device(fingerprint: String) -> LinkedDevice? {
        reload() ? devices.first { $0.publicKeyFingerprint == fingerprint } : nil
    }

    private func read() throws -> [LinkedDevice] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try DeviceLinkCodec.iso8601Decoder.decode([LinkedDevice].self, from: Data(contentsOf: url))
    }

    // MARK: - Actions - Changing

    /// Keeps `device`, replacing one with its ID or key.
    public func remember(_ device: LinkedDevice) -> Bool {
        mutate { current in
            current.removeAll { $0.id == device.id || $0.publicKeyFingerprint == device.publicKeyFingerprint }
            current.insert(device, at: 0)
            return true
        }
    }

    public func remove(_ id: UUID) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else {
            loaded?.removeAll { $0.id == id }
            lastError = nil
            return true
        }
        return mutate { current in
            current.removeAll { $0.id == id }
            return true
        }
    }

    /// Has `change` edit the devices the file has now, and saves them if it returns true. Returns false, with `devices`
    /// as they were, when that fails, and when `requiresFile` and there is none.
    public func mutate(requiresFile: Bool = false, _ change: (inout [LinkedDevice]) -> Bool) -> Bool {
        if requiresFile && !FileManager.default.fileExists(atPath: url.path) {
            (loaded, stamp) = ([], nil)
            return false
        }
        do {
            try withExclusiveLock {
                var current = try read()
                if change(&current) { try write(current) }
                (loaded, stamp) = (current, Stamp(of: url))
            }
            lastError = nil
            return true
        } catch {
            fail(error)
            return false
        }
    }

    private func write(_ devices: [LinkedDevice]) throws {
        guard let data = SecretRedactor.redactStrings(inJSON: try DeviceLinkCodec.iso8601Encoder.encode(devices)) else {
            throw CocoaError(
                .fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Failed to redact paired devices archive."])
        }
        try data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
        chmod(url.deletingLastPathComponent().path, 0o700)
    }

    private func withExclusiveLock(_ body: () throws -> Void) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lock = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        defer { _ = flock(lock, LOCK_UN) }
        try body()
    }

    private func fail(_ error: any Error) {
        lastError = error
        Self.logger.error("Paired devices archive failed: \(error.localizedDescription, privacy: .public)")
    }
}
