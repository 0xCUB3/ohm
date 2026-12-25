import CryptoKit
import Dispatch
import Foundation
import Synchronization

final class BrowserTabStateArchive: BrowserTabStateArchiving, @unchecked Sendable {
    // MARK: - Types

    private struct PendingEntry: Sendable {
        let generation: UInt64
        let data: Data?
    }

    private struct State: Sendable {
        var nextGeneration: UInt64 = 0
        var queuedDirectoryOps = 0
        var pending: [String: PendingEntry] = [:]
        var writtenDigests: [String: SHA256.Digest] = [:]
    }

    // MARK: - Static Variables

    /// One tab's framed state may not exceed this. A page with an enormous
    /// back/forward list is worth less than the disk and main-thread read it
    /// would cost, so it falls back to a plain reload.
    static let defaultMaximumStateByteCount = 4 * 1024 * 1024
    /// How many tabs one profile may keep state for. Beyond this the
    /// least-recently-written states are dropped.
    static let defaultMaximumStatesPerProfile = 100
    static let directoryName = "TabState"
    static let fileExtension = "webarchive-state"

    // MARK: - Variables

    let rootDirectory: URL

    private let maximumStateByteCount: Int
    private let maximumStatesPerProfile: Int
    private let writeQueue: DispatchQueue
    private let fileManager = FileManager.default
    private let state = Mutex(State())

    // MARK: - Initializers

    /// The production archive, or nil when this process has no usable
    /// Application Support directory. A nil archive turns the feature off rather
    /// than failing a launch.
    static func production() -> BrowserTabStateArchive? {
        guard
            let applicationSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first
        else { return nil }
        return BrowserTabStateArchive(
            rootDirectory:
                applicationSupport
                .appendingPathComponent(
                    ProductIdentity.storageDirectoryName,
                    isDirectory: true
                )
                .appendingPathComponent(directoryName, isDirectory: true)
        )
    }

    static func forLaunch(_ environment: BrowserLaunchEnvironment) -> BrowserTabStateArchive? {
        guard environment.requiresIsolation else { return production() }
        guard !environment.isXCTestRuntime, !environment.isSwiftUIPreviewRuntime,
            let identity = environment.persistentIsolationID,
            let base = production()?.rootDirectory
        else { return nil }
        let namespace = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return BrowserTabStateArchive(
            rootDirectory:
                base
                .appendingPathComponent("Isolated", isDirectory: true)
                .appendingPathComponent(namespace, isDirectory: true))
    }

    init(
        rootDirectory: URL,
        maximumStateByteCount: Int = BrowserTabStateArchive.defaultMaximumStateByteCount,
        maximumStatesPerProfile: Int = BrowserTabStateArchive.defaultMaximumStatesPerProfile
    ) {
        precondition(maximumStateByteCount > 0)
        precondition(maximumStatesPerProfile > 0)
        self.rootDirectory = rootDirectory
        self.maximumStateByteCount = maximumStateByteCount
        self.maximumStatesPerProfile = maximumStatesPerProfile
        writeQueue = DispatchQueue(
            label: "com.pauldavis.ohm.tab-state-archive",
            qos: .utility
        )
    }

    // MARK: - Actions - Paths

    func directory(profileID: UUID) -> URL {
        rootDirectory.appendingPathComponent(profileID.uuidString, isDirectory: true)
    }

    func stateFileURL(profileID: UUID, tabID: UUID) -> URL {
        directory(profileID: profileID)
            .appendingPathComponent(tabID.uuidString)
            .appendingPathExtension(Self.fileExtension)
    }

    // MARK: - Actions - Reading

    /// Returns any queued write or removal immediately without blocking the
    /// caller on the write queue, and falls back to `writeQueue.sync` only when
    /// a directory-wide removal or prune is in flight.
    func archivedState(profileID: UUID, tabID: UUID) -> Data? {
        let url = stateFileURL(profileID: profileID, tabID: tabID)
        let key = fileKey(for: url)
        let lookup: (hit: Bool, data: Data?, needsSync: Bool) = state.withLock { state in
            if let entry = state.pending[key] {
                return (true, entry.data, false)
            }
            return (false, nil, state.queuedDirectoryOps > 0)
        }
        if lookup.hit {
            return lookup.data
        }
        if lookup.needsSync {
            return writeQueue.sync { try? Data(contentsOf: url) }
        }
        return try? Data(contentsOf: url)
    }

    // MARK: - Actions - Storage

    private func fileKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    private func directoryPrefix(for directory: URL) -> String {
        let path = directory.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    private func enforceProfileLimit(in directory: URL) {
        let files = stateFiles(in: directory)
        guard files.count > maximumStatesPerProfile else { return }
        let ordered =
            files
            .map { url in
                (
                    url: url,
                    modifiedAt:
                        (try? url.resourceValues(
                            forKeys: [.contentModificationDateKey]
                        ).contentModificationDate) ?? .distantPast
                )
            }
            .sorted { $0.modifiedAt < $1.modifiedAt }
        var evictedKeys: [String] = []
        for entry in ordered.prefix(files.count - maximumStatesPerProfile) {
            try? fileManager.removeItem(at: entry.url)
            evictedKeys.append(fileKey(for: directory.appendingPathComponent(entry.url.lastPathComponent)))
        }
        if !evictedKeys.isEmpty {
            state.withLock { state in
                for key in evictedKeys {
                    state.writtenDigests.removeValue(forKey: key)
                }
            }
        }
    }

    private func stateFiles(in directory: URL) -> [URL] {
        let contents =
            (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        return contents.filter { $0.pathExtension == Self.fileExtension }
    }

    // MARK: - Mutators

    func archive(interactionState: Data, url: URL?, history: Data?, profileID: UUID, tabID: UUID) {
        guard !interactionState.isEmpty || history != nil else { return }
        var encoded = BrowserTabStateEnvelope(interactionState: interactionState, url: url, history: history).encoded()
        // The engine history matters most: past the limit the core's history
        // goes first, and the tab relaunches with what its engine kept.
        if encoded.count > maximumStateByteCount, history != nil, !interactionState.isEmpty {
            encoded = BrowserTabStateEnvelope(interactionState: interactionState, url: url).encoded()
        }
        guard encoded.count <= maximumStateByteCount else {
            // An oversized state must not leave an older, smaller one behind:
            // that stale state would restore a page the tab has moved past.
            removeState(profileID: profileID, tabID: tabID)
            return
        }
        let destination = stateFileURL(profileID: profileID, tabID: tabID)
        let directory = directory(profileID: profileID)
        let key = fileKey(for: destination)
        let dataToWrite = encoded
        let generation = state.withLock { state -> UInt64 in
            state.nextGeneration &+= 1
            let generation = state.nextGeneration
            state.pending[key] = PendingEntry(generation: generation, data: dataToWrite)
            return generation
        }
        writeQueue.async { [self] in
            let digest = SHA256.hash(data: dataToWrite)
            let isUnchanged = state.withLock { $0.writtenDigests[key] == digest }
            let wroteFile: Bool
            if isUnchanged,
                (try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)) != nil
            {
                wroteFile = true
            } else {
                try? fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
                wroteFile = (try? dataToWrite.write(to: destination, options: .atomic)) != nil
            }
            state.withLock { state in
                if wroteFile {
                    state.writtenDigests[key] = digest
                } else {
                    state.writtenDigests.removeValue(forKey: key)
                }
            }
            enforceProfileLimit(in: directory)
            state.withLock { state in
                if state.pending[key]?.generation == generation {
                    state.pending.removeValue(forKey: key)
                }
            }
        }
    }

    func removeState(profileID: UUID, tabID: UUID) {
        let url = stateFileURL(profileID: profileID, tabID: tabID)
        let key = fileKey(for: url)
        let generation = state.withLock { state -> UInt64 in
            state.nextGeneration &+= 1
            let generation = state.nextGeneration
            state.pending[key] = PendingEntry(generation: generation, data: nil)
            return generation
        }
        writeQueue.async { [self] in
            try? fileManager.removeItem(at: url)
            state.withLock { state in
                state.writtenDigests.removeValue(forKey: key)
                if state.pending[key]?.generation == generation {
                    state.pending.removeValue(forKey: key)
                }
            }
        }
    }

    func removeStates(profileID: UUID) {
        let directory = directory(profileID: profileID)
        let prefix = directoryPrefix(for: directory)
        state.withLock { state in
            state.queuedDirectoryOps += 1
            state.pending = state.pending.filter { !$0.key.hasPrefix(prefix) }
        }
        writeQueue.async { [self] in
            try? fileManager.removeItem(at: directory)
            state.withLock { state in
                state.writtenDigests = state.writtenDigests.filter { !$0.key.hasPrefix(prefix) }
                state.queuedDirectoryOps -= 1
            }
        }
    }

    func pruneStates(keeping tabIDsByProfileID: [UUID: Set<UUID>]) {
        let retainedByPrefix = tabIDsByProfileID.map { profileID, tabIDs in
            (
                prefix: directoryPrefix(for: directory(profileID: profileID)),
                retainedFileNames: Set(tabIDs.map { "\($0.uuidString).\(Self.fileExtension)" })
            )
        }
        state.withLock { state in
            state.queuedDirectoryOps += 1
            state.pending = state.pending.filter { key, _ in
                for entry in retainedByPrefix where key.hasPrefix(entry.prefix) {
                    let fileName = String(key.dropFirst(entry.prefix.count))
                    return entry.retainedFileNames.contains(fileName)
                }
                return true
            }
        }
        writeQueue.async { [self] in
            var removedKeys: [String] = []
            for (profileID, tabIDs) in tabIDsByProfileID {
                let directory = directory(profileID: profileID)
                let retainedNames = Set(tabIDs.map(\.uuidString))
                for url in stateFiles(in: directory)
                where !retainedNames.contains(url.deletingPathExtension().lastPathComponent) {
                    try? fileManager.removeItem(at: url)
                    removedKeys.append(fileKey(for: directory.appendingPathComponent(url.lastPathComponent)))
                }
            }
            state.withLock { state in
                for key in removedKeys {
                    state.writtenDigests.removeValue(forKey: key)
                }
                state.queuedDirectoryOps -= 1
            }
        }
    }

    func flushPendingWrites() async {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                continuation.resume()
            }
        }
    }
}
