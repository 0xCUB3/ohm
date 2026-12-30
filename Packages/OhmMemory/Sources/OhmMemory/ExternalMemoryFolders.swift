import Darwin
import Foundation
import Synchronization

#if os(macOS)
    import CoreServices
#endif

/// Pinned `lstat` device and inode identity for an approved external memory folder.
public struct ExternalMemoryRootPin: Sendable, Codable, Equatable {
    public let path: String
    public let device: Int64
    public let inode: UInt64

    public init(path: String, device: Int64, inode: UInt64) {
        self.path = path
        self.device = device
        self.inode = inode
    }

    /// Captures the `lstat` identity of `path` only when it is a real directory (never a symlink).
    public static func capture(at path: String) -> ExternalMemoryRootPin? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return ExternalMemoryRootPin(path: path, device: Int64(st.st_dev), inode: UInt64(st.st_ino))
    }

    /// Returns true iff `path` is still a real directory matching this pin's device and inode.
    public func matches(path: String) -> Bool {
        guard let current = Self.capture(at: path) else { return false }
        return current.device == device && current.inode == inode
    }
}

/// Opt-in read-only local notes folders recalled alongside Ohm's native memory. Empty by default (zero I/O and RAM).
public enum ExternalMemoryPreferences {
    // MARK: - Static Variables

    public static let foldersKey = "ohm.memory.externalFolders"
    public static let pinsKey = "ohm.memory.externalFolderPins"
    public static let didChangeNotification = Notification.Name("app.ohm.memory.externalFoldersDidChange")
    private static let ephemeralIsolationID = "ephemeral-\(UUID().uuidString)"
    public static var sharedDefaults: UserDefaults { UserDefaults(suiteName: sharedSuiteName) ?? .standard }
    /// The defaults of this launch, which an isolated one has to itself.
    public static var sharedSuiteName: String {
        defaultsSuiteName(
            isolatedSession: getenv("OHM_ISOLATED_SESSION").map { String(cString: $0) },
            persistenceID: getenv("OHM_ISOLATED_PERSISTENCE_ID").map { String(cString: $0) })
    }

    // MARK: - Actions

    static func defaultsSuiteName(for environment: [String: String]) -> String {
        defaultsSuiteName(
            isolatedSession: environment["OHM_ISOLATED_SESSION"],
            persistenceID: environment["OHM_ISOLATED_PERSISTENCE_ID"])
    }

    static func defaultsSuiteName(isolatedSession: String?, persistenceID: String?) -> String {
        let rawID = persistenceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isIsolated = isolatedSession == "1" || !rawID.isEmpty
        guard isIsolated else { return "app.ohm.browser" }
        let sanitized = String(
            rawID.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(64))
        let id = sanitized.isEmpty ? ephemeralIsolationID : sanitized
        return "app.ohm.browser.isolated.\(id)"
    }

    static func defaults(for environment: [String: String]) -> UserDefaults {
        UserDefaults(suiteName: defaultsSuiteName(for: environment)) ?? .standard
    }

    public static func load(from defaults: UserDefaults = sharedDefaults) -> [String] {
        guard let raw = defaults.stringArray(forKey: foldersKey), !raw.isEmpty else { return [] }
        return normalized(raw)
    }

    public static func loadPins(from defaults: UserDefaults = sharedDefaults) -> [String: ExternalMemoryRootPin] {
        guard let data = defaults.data(forKey: pinsKey),
            let decoded = try? JSONDecoder().decode([String: ExternalMemoryRootPin].self, from: data)
        else { return [:] }
        return decoded
    }

    public static func save(_ folders: [String], to defaults: UserDefaults = sharedDefaults, notify: Bool = true) {
        let clean = normalized(folders)
        if clean.isEmpty {
            defaults.removeObject(forKey: foldersKey)
            defaults.removeObject(forKey: pinsKey)
        } else {
            let existingPins = loadPins(from: defaults)
            var nextPins: [String: ExternalMemoryRootPin] = [:]
            for path in clean {
                if let kept = existingPins[path] {
                    nextPins[path] = kept
                } else if let captured = ExternalMemoryRootPin.capture(at: path) {
                    nextPins[path] = captured
                }
            }
            defaults.set(clean, forKey: foldersKey)
            if let encoded = try? JSONEncoder().encode(nextPins) {
                defaults.set(encoded, forKey: pinsKey)
            }
        }
        if notify { NotificationCenter.default.post(name: didChangeNotification, object: nil) }
    }

    static func persistPin(_ pin: ExternalMemoryRootPin, for folder: String, to defaults: UserDefaults) {
        var nextPins = loadPins(from: defaults)
        nextPins[folder] = pin
        if let encoded = try? JSONEncoder().encode(nextPins) {
            defaults.set(encoded, forKey: pinsKey)
        }
    }

    private static func normalized(_ folders: [String]) -> [String] {
        var seen = Set<String>()
        return folders.compactMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let path = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            return seen.insert(path).inserted ? path : nil
        }
    }
}

/// Incremental, FSEvents-driven, SQLite FTS5 `.md`/`.txt` index for linked external note folders.
/// Strictly read-only, symlink-safe, root-pinned, and secret-scrubbed with bounded per-file reads and excerpts.
actor ExternalMemoryIndex {
    // MARK: - Types

    fileprivate struct DirectoryStamp: Sendable, Equatable {
        let device: Int64
        let inode: UInt64
        let modifiedNanoseconds: Int64
        let changedNanoseconds: Int64

        /// Captures a real directory's identity and timestamps via `lstat`; returns `nil` for symlinks or non-dirs.
        static func capture(at path: String) -> DirectoryStamp? {
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
            return DirectoryStamp(
                device: Int64(st.st_dev), inode: UInt64(st.st_ino),
                modifiedNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                changedNanoseconds: Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec))
        }
    }

    fileprivate struct VerifiedRoot: Sendable {
        let pin: ExternalMemoryRootPin
        let canonicalPath: String
        let label: String
        let folderStamp: DirectoryStamp
    }

    /// What was read of a file, good for as long as its stamp is the same.
    private final class CachedBody {
        let stamp: MemoryFileStamp
        let title: String
        let scrubbedBody: String

        init(stamp: MemoryFileStamp, title: String, scrubbedBody: String) {
            (self.stamp, self.title, self.scrubbedBody) = (stamp, title, scrubbedBody)
        }
    }

    private struct PendingEvents: Sendable {
        var changedPaths: Set<String> = []
        var needsRescan = false
        var isDrainScheduled = false
    }

    private final class ChangeObserver: @unchecked Sendable {
        private let token: any NSObjectProtocol

        init(owner: ExternalMemoryIndex) {
            self.token = NotificationCenter.default.addObserver(
                forName: ExternalMemoryPreferences.didChangeNotification, object: nil, queue: nil
            ) { [weak owner] _ in
                guard let owner else { return }
                Task(priority: .utility) {
                    await owner.handleFoldersDidChange()
                }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    #if os(macOS)
        private final class FolderWatchStream: @unchecked Sendable {
            private final class CallbackContext: @unchecked Sendable {
                weak var owner: ExternalMemoryIndex?
                let rootPath: String
                let verifiedRootPrefix: String
                let pending = Mutex<PendingEvents>(PendingEvents())

                init(owner: ExternalMemoryIndex, rootPath: String, canonicalRoot: String) {
                    self.owner = owner
                    self.rootPath = rootPath
                    self.verifiedRootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
                }

                func record(paths: [String], flags: [FSEventStreamEventFlags]) {
                    let shouldSchedule = pending.withLock { state -> Bool in
                        for (rawPath, flag) in zip(paths, flags) {
                            if flag & Self.rescanFlags != 0 {
                                state.needsRescan = true
                                state.changedPaths.removeAll()
                                break
                            }
                            if let eventPath = canonicalPathIfVisible(for: rawPath) {
                                state.changedPaths.insert(eventPath)
                            }
                        }
                        guard state.needsRescan || !state.changedPaths.isEmpty, !state.isDrainScheduled else {
                            return false
                        }
                        state.isDrainScheduled = true
                        return true
                    }
                    guard shouldSchedule, let owner else { return }
                    let root = rootPath
                    Task(priority: .utility) {
                        await owner.drainPendingEvents(for: root)
                    }
                }

                func takePending() -> (paths: Set<String>, needsRescan: Bool) {
                    pending.withLock { state in
                        let result = (state.changedPaths, state.needsRescan)
                        state.changedPaths.removeAll()
                        state.needsRescan = false
                        state.isDrainScheduled = false
                        return result
                    }
                }

                private func canonicalPathIfVisible(for canonicalEventPath: String) -> String? {
                    let normalized =
                        canonicalEventPath.count > 1 && canonicalEventPath.hasSuffix("/")
                        ? String(canonicalEventPath.dropLast()) : canonicalEventPath
                    let canonicalRoot = String(verifiedRootPrefix.dropLast())
                    if normalized == canonicalRoot { return canonicalRoot }
                    guard normalized.hasPrefix(verifiedRootPrefix) else { return nil }
                    let relative = normalized.dropFirst(verifiedRootPrefix.count)
                    guard !ExternalMemoryIndex.isHiddenRelativePath(relative) else { return nil }
                    return normalized
                }

                private static let rescanFlags = FSEventStreamEventFlags(
                    kFSEventStreamEventFlagMustScanSubDirs
                        | kFSEventStreamEventFlagUserDropped
                        | kFSEventStreamEventFlagKernelDropped
                        | kFSEventStreamEventFlagEventIdsWrapped
                        | kFSEventStreamEventFlagRootChanged)
            }

            private struct StreamHandle: @unchecked Sendable {
                let ref: FSEventStreamRef
            }

            private let context: CallbackContext
            private let streamLock = Mutex<StreamHandle?>(nil)
            let canonicalRoot: String
            let pin: ExternalMemoryRootPin

            init?(owner: ExternalMemoryIndex, rootPath: String, canonicalRoot: String, pin: ExternalMemoryRootPin) {
                self.canonicalRoot = canonicalRoot
                self.pin = pin
                let callbackContext = CallbackContext(owner: owner, rootPath: rootPath, canonicalRoot: canonicalRoot)
                self.context = callbackContext

                var fsContext = FSEventStreamContext(
                    version: 0,
                    info: Unmanaged.passRetained(callbackContext).toOpaque(),
                    retain: { pointer in
                        guard let pointer else { return nil }
                        _ = Unmanaged<CallbackContext>.fromOpaque(pointer).retain()
                        return UnsafeRawPointer(pointer)
                    },
                    release: { pointer in
                        guard let pointer else { return }
                        Unmanaged<CallbackContext>.fromOpaque(pointer).release()
                    },
                    copyDescription: nil)

                let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
                    guard let info else { return }
                    let ctx = Unmanaged<CallbackContext>.fromOpaque(info).takeUnretainedValue()
                    let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
                    let count = min(numEvents, paths.count)
                    guard count > 0 else { return }
                    let flags = (0..<count).map { eventFlags[$0] }
                    ctx.record(paths: Array(paths.prefix(count)), flags: flags)
                }

                let flags = FSEventStreamCreateFlags(
                    kFSEventStreamCreateFlagUseCFTypes
                        | kFSEventStreamCreateFlagFileEvents
                        | kFSEventStreamCreateFlagNoDefer)
                guard
                    let stream = FSEventStreamCreate(
                        nil, callback, &fsContext, [canonicalRoot] as CFArray,
                        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags)
                else {
                    return nil
                }
                FSEventStreamSetDispatchQueue(stream, ExternalMemoryIndex.watchQueue)
                guard FSEventStreamStart(stream) else {
                    FSEventStreamInvalidate(stream)
                    FSEventStreamRelease(stream)
                    return nil
                }
                let handle = StreamHandle(ref: stream)
                streamLock.withLock { $0 = handle }
            }

            func takePending() -> (paths: Set<String>, needsRescan: Bool) {
                context.takePending()
            }

            func stop() {
                let stream = streamLock.withLock { current -> StreamHandle? in
                    let old = current
                    current = nil
                    return old
                }
                guard let stream else { return }
                FSEventStreamStop(stream.ref)
                FSEventStreamInvalidate(stream.ref)
                FSEventStreamRelease(stream.ref)
            }

            deinit {
                stop()
            }
        }
    #endif

    // MARK: - Static Variables

    static let maxFileBytes = 131_072
    static let maxExcerptChars = 480
    private static let extensions: Set<String> = ["md", "txt"]
    private static let stopwords: Set<String> = [
        "and", "are", "but", "for", "from", "has", "have", "how", "into", "not", "that", "the", "this", "was",
        "what", "when", "where", "who", "why", "will", "with", "you", "your",
    ]
    #if os(macOS)
        private static let watchQueue = DispatchQueue(label: "app.ohm.memory.external-fsevents", qos: .utility)
    #endif

    // MARK: - Variables

    private let folderIndex: ExternalFolderIndex
    private let foldersProvider: (@Sendable () -> [String])?
    /// Where the folders' pins are kept, or nil to pin them only for as long as this index lives.
    private let pinDefaults: UserDefaults?
    private let bodyCache = NSCache<NSString, CachedBody>()
    private var changeObserver: ChangeObserver?
    private var sessionPins: [String: ExternalMemoryRootPin] = [:]
    private var activeRoots: [String: VerifiedRoot] = [:]
    #if os(macOS)
        private var watchStreams: [String: FolderWatchStream] = [:]
        var activeWatcherCount: Int { watchStreams.count }
    #endif

    private(set) var scanCount = 0
    private(set) var fileIndexCount = 0
    private(set) var incrementalUpdateCount = 0

    // MARK: - Initializers

    /// `pinSuite` names the defaults that hold each folder's approved identity. Without one nothing is stored.
    init(databaseURL: URL? = nil, pinSuite: String? = nil, foldersProvider: (@Sendable () -> [String])? = nil) {
        self.folderIndex = ExternalFolderIndex(databaseURL: databaseURL)
        self.foldersProvider = foldersProvider
        pinDefaults = pinSuite.map { UserDefaults(suiteName: $0) ?? .standard }
        bodyCache.countLimit = 32
    }

    // MARK: - Actions - Lifecycle

    func close() {
        #if os(macOS)
            for stream in watchStreams.values { stream.stop() }
            watchStreams.removeAll()
        #endif
        activeRoots.removeAll()
        sessionPins.removeAll()
        bodyCache.removeAllObjects()
        folderIndex.close()
    }

    /// Stops watchers for removed roots and prunes their rows from `ext_roots`, `ext_files`, and `ext_fts`
    /// (including when `folders` becomes empty).
    func reconcileActiveFolders(_ folders: [String]) {
        let active = Set(folders)
        pruneRemovedRoots(keeping: active)
        if folderIndex.hasOpenOrExistingDatabase { try? folderIndex.pruneInactiveRoots(keeping: active) }
        if active.isEmpty { close() }
    }

    private func handleFoldersDidChange() {
        guard let foldersProvider else { return }
        reconcileActiveFolders(foldersProvider())
    }

    private func ensureChangeObserver() {
        guard changeObserver == nil, foldersProvider != nil else { return }
        changeObserver = ChangeObserver(owner: self)
    }

    // MARK: - Actions - Recall

    func candidates(in folders: [String], query: String?, limit: Int) -> [MemoryRouteCandidate] {
        guard limit > 0, let query else { return [] }
        let terms = Self.tokens(in: query)
        guard !terms.isEmpty else { return [] }
        let verified = syncRoots(in: folders)
        guard !verified.isEmpty,
            let hits = try? folderIndex.search(
                query: query, roots: Array(verified.keys), limit: min(max(limit * 3, 24), 256))
        else { return [] }
        var results: [MemoryRouteCandidate] = []
        var stale: [(root: String, path: String)] = []
        var updated: [ExternalFolderIndex.UpsertItem] = []
        for hit in hits {
            guard results.count < limit else { break }
            guard let root = verified[hit.file.root] else { continue }
            guard let item = item(at: hit.file.path, in: root) else {
                stale.append((hit.file.root, hit.file.path))
                continue
            }
            if item.file.stamp != hit.file.stamp {
                updated.append(item)
                if terms.isDisjoint(with: Self.tokens(in: item.file.title).union(Self.tokens(in: item.body))) {
                    continue
                }
            }
            results.append(
                Self.candidate(
                    item.file, label: root.label, excerpt: Self.excerpt(from: item.body, matching: terms),
                    rank: hit.rank))
        }
        if !stale.isEmpty || !updated.isEmpty { apply(removals: stale, upserts: updated) }
        return results
    }

    /// Every note in `folders`, newest first.
    func notes(in folders: [String], limit: Int) -> [MemoryRouteCandidate] {
        let verified = syncRoots(in: folders)
        let files = (try? folderIndex.listFiles(roots: Array(verified.keys), limit: limit)) ?? []
        return files.compactMap { file in
            guard let root = verified[file.root],
                !Self.hasSymlinkComponent(path: file.path, under: root.canonicalPath),
                MemoryFileStamp.of(path: file.path) != nil
            else { return nil }
            return Self.candidate(file, label: root.label, excerpt: file.excerpt, rank: 0)
        }
    }

    func note(id: String, in folders: [String]) -> (title: String, path: String, body: String)? {
        let verified = syncRoots(in: folders)
        guard let file = try? folderIndex.file(id: id, roots: Array(verified.keys)), let root = verified[file.root],
            let item = item(at: file.path, in: root)
        else { return nil }
        return (item.file.title, item.file.path, item.body)
    }

    private static func candidate(
        _ file: ExternalFolderIndex.FileRecord, label: String, excerpt: String, rank: Double
    ) -> MemoryRouteCandidate {
        MemoryRouteCandidate(
            id: file.id, owner: .shared, file: file.path, title: file.title, scopeLabel: "Notes · \(label)",
            kind: "note", excerpt: excerpt, tokenCost: MemoryRouter.estimatedTokens(excerpt), pin: false,
            updatedAt: Double(file.stamp.modifiedNanoseconds) / 1e9, hitCount: 0, stamp: file.stamp,
            reason: .lexicalBM25, lexicalRank: rank, isExternal: true, verifiedOnDisk: true)
    }

    // MARK: - Actions - Sync & Incremental Updates

    private func syncRoots(in folders: [String]) -> [String: VerifiedRoot] {
        ensureChangeObserver()
        guard !folders.isEmpty else {
            reconcileActiveFolders([])
            return [:]
        }
        pruneRemovedRoots(keeping: Set(folders))
        let persistedPins = pinDefaults.map(ExternalMemoryPreferences.loadPins(from:)) ?? [:]
        var verified: [String: VerifiedRoot] = [:]
        for folder in folders {
            guard let stamp = DirectoryStamp.capture(at: folder),
                let pin = verifyRootPin(for: folder, current: stamp, persistedPins: persistedPins)
            else {
                teardownRoot(folder)
                continue
            }
            let label = URL(fileURLWithPath: folder, isDirectory: true).lastPathComponent
            let root = VerifiedRoot(
                pin: pin, canonicalPath: Self.canonicalPath(folder), label: label.isEmpty ? "Notes" : label,
                folderStamp: stamp)
            let previous = activeRoots[folder]
            let isKnown = previous?.pin == pin && isWatching(root)
            if !isKnown {
                if let stored = try? folderIndex.rootRecord(for: folder),
                    stored.device != pin.device || stored.inode != pin.inode
                {
                    try? folderIndex.removeRoot(folder)
                }
                // Start watching before the scan, so offline nested edits and edits during scanning are both detected
                // without re-reading unchanged files.
                watch(root)
            }
            follow(root, after: isKnown ? previous : nil)
            verified[folder] = root
        }
        try? folderIndex.pruneInactiveRoots(keeping: Set(verified.keys))
        return verified
    }

    #if os(macOS)
        private func isWatching(_ root: VerifiedRoot) -> Bool {
            watchStreams[root.pin.path].map { $0.canonicalRoot == root.canonicalPath && $0.pin == root.pin } ?? false
        }

        private func watch(_ root: VerifiedRoot) {
            guard !isWatching(root) else { return }
            watchStreams[root.pin.path]?.stop()
            watchStreams[root.pin.path] = FolderWatchStream(
                owner: self, rootPath: root.pin.path, canonicalRoot: root.canonicalPath, pin: root.pin)
        }

        /// Follows what the folder's watcher saw since last time.
        private func applyPendingEvents(in root: VerifiedRoot) {
            guard let (paths, needsRescan) = watchStreams[root.pin.path]?.takePending() else { return }
            if needsRescan {
                reconcileRoot(root)
            } else if !paths.isEmpty {
                applyIncrementalPaths(paths, in: root)
            }
        }

        func drainPendingEvents(for folder: String) {
            guard let known = activeRoots[folder], watchStreams[folder] != nil else { return }
            guard let stamp = DirectoryStamp.capture(at: folder), stamp.device == known.pin.device,
                stamp.inode == known.pin.inode
            else { return teardownRoot(folder) }
            let root = VerifiedRoot(
                pin: known.pin, canonicalPath: known.canonicalPath, label: known.label, folderStamp: stamp)
            follow(root, after: known)
        }
    #else
        // Only a Mac links folders. Elsewhere nothing watches them, so every question looks through them again.
        private func isWatching(_: VerifiedRoot) -> Bool { false }
        private func watch(_: VerifiedRoot) {}
        private func applyPendingEvents(in _: VerifiedRoot) {}
    #endif

    /// Takes `root` as it is now, and reads again what changed since `known`.
    private func follow(_ root: VerifiedRoot, after known: VerifiedRoot?) {
        activeRoots[root.pin.path] = root
        // What the watcher saw so far can be older than what changed in the folder itself.
        if known?.folderStamp != root.folderStamp { reconcileRoot(root) }
        applyPendingEvents(in: root)
    }

    private func pruneRemovedRoots(keeping active: Set<String>) {
        sessionPins = sessionPins.filter { active.contains($0.key) }
        for root in activeRoots.keys where !active.contains(root) { teardownRoot(root) }
    }

    private func teardownRoot(_ root: String) {
        #if os(macOS)
            watchStreams.removeValue(forKey: root)?.stop()
        #endif
        activeRoots[root] = nil
        bodyCache.removeAllObjects()
        try? folderIndex.removeRoot(root)
    }

    /// Full root manifest reconciliation: enumerates real directories/files and reads ONLY new or changed files.
    private func reconcileRoot(_ root: VerifiedRoot) {
        scanCount += 1
        let folder = root.pin.path
        let known = (try? folderIndex.manifestStamps(for: folder)) ?? [:]
        let found = Self.scan(under: folder)
        let record = ExternalFolderIndex.RootRecord(root)
        let removals = Set(known.keys).subtracting(found.map(\.path)).map { (root: folder, path: $0) }
        let upserts = found.filter { known[$0.path] != $0.stamp }.compactMap { item(at: $0.path, in: root) }
        guard !removals.isEmpty || !upserts.isEmpty || (try? folderIndex.rootRecord(for: folder)) != record else {
            return
        }
        apply(removals: removals, upserts: upserts, scanned: record)
    }

    /// Incrementally updates only the paths reported by FSEvents without rescanning unchanged files.
    private func applyIncrementalPaths(_ paths: Set<String>, in root: VerifiedRoot) {
        incrementalUpdateCount += 1
        let folder = root.pin.path
        let known = (try? folderIndex.manifestStamps(for: folder)) ?? [:]
        var removals: [(root: String, path: String)] = []
        var upserts: [ExternalFolderIndex.UpsertItem] = []
        for path in paths.sorted() where path != root.canonicalPath && path != folder {
            var st = stat()
            guard !Self.hasSymlinkComponent(path: path, under: root.canonicalPath), lstat(path, &st) == 0 else {
                removals.append((folder, path))
                continue
            }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                upserts += Self.scan(under: path).filter { known[$0.path] != $0.stamp }
                    .compactMap { item(at: $0.path, in: root) }
            case S_IFREG:
                guard Self.isNote(URL(fileURLWithPath: path)), let stamp = MemoryFileStamp.of(path: path),
                    known[path] != stamp
                else { continue }
                if let item = item(at: path, in: root) {
                    upserts.append(item)
                } else {
                    removals.append((folder, path))
                }
            default: removals.append((folder, path))
            }
        }
        guard !removals.isEmpty || !upserts.isEmpty else { return }
        apply(removals: removals, upserts: upserts, scanned: .init(root))
    }

    private func apply(
        removals: [(root: String, path: String)], upserts: [ExternalFolderIndex.UpsertItem],
        scanned root: ExternalFolderIndex.RootRecord? = nil
    ) {
        if !removals.isEmpty { bodyCache.removeAllObjects() }
        fileIndexCount += upserts.count
        try? folderIndex.apply(removals: removals, upserts: upserts, scanned: root)
    }

    /// The notes in `directory` and the real folders under it, leaving out hidden files and symlinks.
    private static func scan(under directory: String) -> [(path: String, stamp: MemoryFileStamp)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: URL(fileURLWithPath: directory, isDirectory: true), includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles])
        else { return [] }
        var found: [(path: String, stamp: MemoryFileStamp)] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true
                || values?.isDirectory == true && DirectoryStamp.capture(at: url.path) == nil
            {
                enumerator.skipDescendants()
            } else if values?.isRegularFile == true, isNote(url), let stamp = MemoryFileStamp.of(path: url.path) {
                found.append((url.path, stamp))
            }
        }
        return found
    }

    private static func isNote(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    // MARK: - Actions - Security & File Loading

    private func verifyRootPin(
        for folder: String, current: DirectoryStamp, persistedPins: [String: ExternalMemoryRootPin]
    ) -> ExternalMemoryRootPin? {
        let pin = ExternalMemoryRootPin(path: folder, device: current.device, inode: current.inode)
        if let expected = persistedPins[folder] ?? sessionPins[folder] {
            return expected.device == current.device && expected.inode == current.inode ? pin : nil
        }
        sessionPins[folder] = pin
        if let pinDefaults { ExternalMemoryPreferences.persistPin(pin, for: folder, to: pinDefaults) }
        return pin
    }

    /// The scrubbed note at `path`, when it is a regular file that lies in the root by way of no symlink.
    private func item(at path: String, in root: VerifiedRoot) -> ExternalFolderIndex.UpsertItem? {
        guard !Self.hasSymlinkComponent(path: path, under: root.canonicalPath),
            let note = body(at: path, verifiedRoot: root.canonicalPath)
        else { return nil }
        return ExternalFolderIndex.UpsertItem(
            file: ExternalFolderIndex.FileRecord(
                id: "ext-" + MemoryVault.sha256Hex(Data(path.utf8)).prefix(16), root: root.pin.path, path: path,
                folderLabel: root.label, title: note.title,
                excerpt: Self.excerpt(from: note.scrubbedBody, matching: []),
                stamp: note.stamp),
            body: note.scrubbedBody)
    }

    private func body(at path: String, verifiedRoot: String) -> CachedBody? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
            Self.isDescriptorInsideRoot(fd: fd, verifiedRoot: verifiedRoot)
        else { return nil }
        let stamp = MemoryFileStamp(st)
        if let cached = bodyCache.object(forKey: path as NSString), cached.stamp == stamp { return cached }

        let readSize = min(Int(max(0, st.st_size)), Self.maxFileBytes)
        guard readSize > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: readSize)
        var totalRead = 0
        while totalRead < readSize {
            let count = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: totalRead), readSize - totalRead)
            }
            if count > 0 {
                totalRead += count
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        guard totalRead > 0 else { return nil }
        let body = MemoryRiskScanner.scrubSecrets(String(decoding: buffer.prefix(totalRead), as: UTF8.self)).scrubbed
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path)
        let heading = body.split(separator: "\n", maxSplits: 6)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("#") }
            .map { String($0.drop(while: { $0 == "#" || $0 == " " }).prefix(120)) }
        let title = heading.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        let note = CachedBody(
            stamp: stamp, title: MemoryRiskScanner.scrubSecrets(title).scrubbed, scrubbedBody: body)
        bodyCache.setObject(note, forKey: path as NSString)
        return note
    }

    private static func hasSymlinkComponent(path: String, under root: String) -> Bool {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return true }
        var cursor = root
        let relative = path.dropFirst(prefix.count)
        for component in relative.split(separator: "/") {
            cursor += "/" + component
            var st = stat()
            if lstat(cursor, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                return true
            }
        }
        return false
    }

    private static func isHiddenRelativePath(_ relative: Substring) -> Bool {
        relative.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private static func canonicalPath(_ path: String) -> String {
        if let resolved = Darwin.realpath(path, nil) {
            defer { Darwin.free(resolved) }
            return String(cString: resolved)
        }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func isDescriptorInsideRoot(fd: Int32, verifiedRoot: String) -> Bool {
        var pathBuffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.fcntl(fd, F_GETPATH, &pathBuffer) == 0 else { return false }
        let fdPath = String(decoding: pathBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let prefix = verifiedRoot.hasSuffix("/") ? verifiedRoot : verifiedRoot + "/"
        return fdPath.hasPrefix(prefix)
    }

    private static func tokens(in text: String) -> Set<String> {
        Set(
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.compactMap { raw in
                raw.count >= 2 && !stopwords.contains(String(raw)) ? String(raw) : nil
            })
    }

    private static func excerpt(from body: String, matching terms: Set<String>) -> String {
        guard body.count > maxExcerptChars else { return body }
        let lower = body.lowercased()
        let hit = terms.compactMap { lower.range(of: $0)?.lowerBound }.min()
        let offset = hit.map { max(0, body.distance(from: body.startIndex, to: $0) - 80) } ?? 0
        let start = body.index(body.startIndex, offsetBy: offset)
        let end = body.index(start, offsetBy: min(maxExcerptChars, body.distance(from: start, to: body.endIndex)))
        return String(body[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension ExternalFolderIndex.RootRecord {
    fileprivate init(_ root: ExternalMemoryIndex.VerifiedRoot) {
        self.init(
            root: root.pin.path, device: root.pin.device, inode: root.pin.inode, label: root.label,
            lastScanNanoseconds: root.folderStamp.modifiedNanoseconds)
    }
}
