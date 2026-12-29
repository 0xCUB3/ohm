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
    public static var sharedDefaults: UserDefaults {
        let isolatedFlag = getenv("OHM_ISOLATED_SESSION").map { String(cString: $0) }
        let persistenceID = getenv("OHM_ISOLATED_PERSISTENCE_ID").map { String(cString: $0) }
        return UserDefaults(
            suiteName: defaultsSuiteName(isolatedSession: isolatedFlag, persistenceID: persistenceID)) ?? .standard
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

    private struct DirectoryStamp: Sendable, Equatable {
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

    private struct VerifiedRoot: Sendable {
        let pin: ExternalMemoryRootPin
        let canonicalPath: String
        let label: String
        let folderStamp: DirectoryStamp
    }

    private struct LoadedFile: Sendable {
        let stamp: MemoryFileStamp
        let title: String
        let scrubbedBody: String
        let excerpt: String
    }

    private struct CachedBody: Sendable {
        let stamp: MemoryFileStamp
        let title: String
        let scrubbedBody: String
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
    private static let maxCachedBodies = 32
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
    private var changeObserver: ChangeObserver?
    private var sessionPins: [String: ExternalMemoryRootPin] = [:]
    private var activeRoots: [String: VerifiedRoot] = [:]
    private var pinsCache: (suiteKey: String, data: Data?, pins: [String: ExternalMemoryRootPin])?
    private var bodyCache: [String: CachedBody] = [:]
    private var bodyCacheOrder: [String] = []
    #if os(macOS)
        private var watchStreams: [String: FolderWatchStream] = [:]
        var activeWatcherCount: Int { watchStreams.count }
    #else
        private var subdirectoryStamps: [String: [(path: String, stamp: DirectoryStamp)]] = [:]
    #endif

    private(set) var scanCount = 0
    private(set) var fileIndexCount = 0
    private(set) var incrementalUpdateCount = 0

    // MARK: - Initializers

    init(databaseURL: URL? = nil, foldersProvider: (@Sendable () -> [String])? = nil) {
        self.folderIndex = ExternalFolderIndex(databaseURL: databaseURL)
        self.foldersProvider = foldersProvider
    }

    // MARK: - Actions - Lifecycle

    func close() {
        #if os(macOS)
            for stream in watchStreams.values { stream.stop() }
            watchStreams.removeAll()
        #else
            subdirectoryStamps.removeAll()
        #endif
        activeRoots.removeAll()
        sessionPins.removeAll()
        bodyCache.removeAll()
        bodyCacheOrder.removeAll()
        folderIndex.close()
    }

    /// Stops watchers for removed roots and prunes their rows from `ext_roots`, `ext_files`, and `ext_fts`
    /// (including when `folders` becomes empty).
    func reconcileActiveFolders(_ folders: [String]) {
        if folders.isEmpty {
            #if os(macOS)
                for stream in watchStreams.values { stream.stop() }
                watchStreams.removeAll()
            #else
                subdirectoryStamps.removeAll()
            #endif
            activeRoots.removeAll()
            sessionPins.removeAll()
            pinsCache = nil
            bodyCache.removeAll()
            bodyCacheOrder.removeAll()
            if folderIndex.hasOpenOrExistingDatabase {
                try? folderIndex.pruneInactiveRoots(keeping: [])
            }
            folderIndex.close()
            return
        }
        let activeSet = Set(folders)
        pruneRemovedRoots(keeping: activeSet)
        if folderIndex.hasOpenOrExistingDatabase {
            try? folderIndex.pruneInactiveRoots(keeping: activeSet)
        }
    }

    private func handleFoldersDidChange() {
        guard let foldersProvider else { return }
        reconcileActiveFolders(foldersProvider())
    }

    private func ensureChangeObserver() {
        guard changeObserver == nil, foldersProvider != nil else { return }
        changeObserver = ChangeObserver(owner: self)
    }

    func indexedFileCount(in folders: [String]? = nil) -> Int {
        (try? folderIndex.fileCount(for: folders)) ?? 0
    }

    // MARK: - Actions - Recall

    func candidates(
        in folders: [String], query: String?, limit: Int,
        pins: [String: ExternalMemoryRootPin]? = nil,
        defaultsSuite: String? = nil
    ) -> [MemoryRouteCandidate] {
        guard limit > 0, let query else { return [] }
        let terms = Self.tokens(in: query)
        guard !terms.isEmpty else { return [] }
        let verified = syncRoots(in: folders, pins: pins, defaultsSuite: defaultsSuite)
        guard !verified.isEmpty else { return [] }
        let rootList = Array(verified.keys)
        let fetchLimit = min(max(limit * 3, 24), 256)
        guard let hits = try? folderIndex.search(query: query, roots: rootList, limit: fetchLimit) else {
            return []
        }
        var results: [MemoryRouteCandidate] = []
        results.reserveCapacity(min(limit, hits.count))
        var stalePaths: [String] = []
        var updatedItems: [ExternalFolderIndex.UpsertItem] = []

        for hit in hits {
            guard results.count < limit else { break }
            guard let rootInfo = verified[hit.file.root] else { continue }
            guard !Self.hasSymlinkComponent(path: hit.file.path, under: rootInfo.canonicalPath),
                let loaded = loadScrubbedFile(at: hit.file.path, verifiedRoot: rootInfo.canonicalPath)
            else {
                stalePaths.append(hit.file.path)
                continue
            }
            let effectiveTitle = loaded.title
            let effectiveBody = loaded.scrubbedBody
            let effectiveStamp = loaded.stamp
            if effectiveStamp != hit.file.stamp {
                updatedItems.append(
                    ExternalFolderIndex.UpsertItem(
                        id: hit.file.id, root: hit.file.root, path: hit.file.path,
                        folderLabel: rootInfo.label, title: effectiveTitle,
                        excerpt: loaded.excerpt, body: effectiveBody, stamp: effectiveStamp))
                let combinedTokens = Self.tokens(in: effectiveTitle).union(Self.tokens(in: effectiveBody))
                if terms.intersection(combinedTokens).isEmpty { continue }
            }
            let snippet = Self.excerpt(from: effectiveBody, matching: terms)
            results.append(
                MemoryRouteCandidate(
                    id: hit.file.id, owner: .shared, file: hit.file.path, title: effectiveTitle,
                    scopeLabel: "Notes · \(rootInfo.label)", kind: "note", excerpt: snippet,
                    tokenCost: MemoryRouter.estimatedTokens(snippet), pin: false,
                    updatedAt: Double(effectiveStamp.modifiedNanoseconds) / 1e9, hitCount: 0,
                    stamp: effectiveStamp, reason: .lexicalBM25, lexicalRank: hit.rank,
                    isExternal: true, verifiedOnDisk: true))
        }

        if !stalePaths.isEmpty || !updatedItems.isEmpty {
            try? folderIndex.inTransaction {
                for path in stalePaths {
                    evictCachedBody(for: path)
                    try folderIndex.removeFile(path: path)
                }
                for item in updatedItems {
                    fileIndexCount += 1
                    try folderIndex.upsertFile(item)
                }
            }
        }
        return results
    }

    /// Every note in `folders`, newest first.
    func notes(
        in folders: [String], limit: Int,
        pins: [String: ExternalMemoryRootPin]? = nil,
        defaultsSuite: String? = nil
    ) -> [MemoryRouteCandidate] {
        guard limit > 0 else { return [] }
        let verified = syncRoots(in: folders, pins: pins, defaultsSuite: defaultsSuite)
        guard !verified.isEmpty else { return [] }
        guard let records = try? folderIndex.listFiles(roots: Array(verified.keys), limit: limit) else {
            return []
        }
        return records.compactMap { record in
            guard let rootInfo = verified[record.root],
                !Self.hasSymlinkComponent(path: record.path, under: rootInfo.canonicalPath),
                MemoryFileStamp.of(path: record.path) != nil
            else { return nil }
            return MemoryRouteCandidate(
                id: record.id, owner: .shared, file: record.path, title: record.title,
                scopeLabel: "Notes · \(rootInfo.label)", kind: "note", excerpt: record.excerpt,
                tokenCost: MemoryRouter.estimatedTokens(record.excerpt), pin: false,
                updatedAt: Double(record.stamp.modifiedNanoseconds) / 1e9, hitCount: 0,
                stamp: record.stamp, reason: .lexicalBM25, lexicalRank: 0,
                isExternal: true, verifiedOnDisk: true)
        }
    }

    func note(
        id: String, in folders: [String],
        pins: [String: ExternalMemoryRootPin]? = nil,
        defaultsSuite: String? = nil
    ) -> (title: String, path: String, body: String)? {
        let verified = syncRoots(in: folders, pins: pins, defaultsSuite: defaultsSuite)
        guard !verified.isEmpty,
            let record = try? folderIndex.file(id: id, roots: Array(verified.keys)),
            let rootInfo = verified[record.root],
            !Self.hasSymlinkComponent(path: record.path, under: rootInfo.canonicalPath),
            let loaded = loadScrubbedFile(at: record.path, verifiedRoot: rootInfo.canonicalPath)
        else { return nil }
        return (loaded.title, record.path, loaded.scrubbedBody)
    }

    // MARK: - Actions - Sync & Incremental Updates

    private func syncRoots(
        in folders: [String], pins: [String: ExternalMemoryRootPin]?, defaultsSuite: String?
    ) -> [String: VerifiedRoot] {
        ensureChangeObserver()
        guard !folders.isEmpty else {
            reconcileActiveFolders([])
            return [:]
        }
        let targetDefaults =
            defaultsSuite.flatMap { UserDefaults(suiteName: $0) }
            ?? (pins == nil ? ExternalMemoryPreferences.sharedDefaults : nil)
        let persistedPins = loadPersistedPins(explicit: pins, defaults: targetDefaults, suiteName: defaultsSuite)
        let activeFolderSet = Set(folders)

        pruneRemovedRoots(keeping: activeFolderSet)

        var verified: [String: VerifiedRoot] = [:]
        verified.reserveCapacity(folders.count)

        for folder in folders {
            guard let currentDirStamp = DirectoryStamp.capture(at: folder),
                let verifiedPin = verifyRootPin(
                    for: folder, current: currentDirStamp, persistedPins: persistedPins, persistTo: targetDefaults)
            else {
                teardownRoot(folder, removeFromIndex: true)
                continue
            }
            let canonical = Self.canonicalPath(verifiedPin.path)
            let label = URL(fileURLWithPath: verifiedPin.path, isDirectory: true).lastPathComponent
            let rootInfo = VerifiedRoot(
                pin: verifiedPin, canonicalPath: canonical,
                label: label.isEmpty ? "Notes" : label, folderStamp: currentDirStamp)

            if let existing = activeRoots[folder], existing.pin == verifiedPin {
                #if os(macOS)
                    if let stream = watchStreams[folder] {
                        let (changedPaths, needsRescan) = stream.takePending()
                        if needsRescan {
                            reconcileRoot(rootInfo)
                        } else if !changedPaths.isEmpty {
                            applyIncrementalPaths(changedPaths, in: rootInfo)
                        } else if existing.folderStamp != currentDirStamp {
                            reconcileRoot(rootInfo)
                        }
                    } else {
                        ensureWatcher(for: rootInfo)
                        reconcileRoot(rootInfo)
                    }
                #else
                    if !isSubdirectoryTreeCurrent(root: folder, currentStamp: currentDirStamp, previous: existing) {
                        reconcileRoot(rootInfo)
                    }
                #endif
                activeRoots[folder] = rootInfo
                verified[folder] = rootInfo
                continue
            }

            // Root is new to this activation or its identity changed: start watching before the manifest stat scan
            // so offline nested edits and edits during scanning are both detected without re-reading unchanged files.
            let storedRoot = try? folderIndex.rootRecord(for: folder)
            if let storedRoot, storedRoot.device != verifiedPin.device || storedRoot.inode != verifiedPin.inode {
                try? folderIndex.removeRoot(folder)
            }
            #if os(macOS)
                ensureWatcher(for: rootInfo)
            #endif
            reconcileRoot(rootInfo)
            #if os(macOS)
                if let stream = watchStreams[folder] {
                    let (changedPaths, needsRescan) = stream.takePending()
                    if needsRescan {
                        reconcileRoot(rootInfo)
                    } else if !changedPaths.isEmpty {
                        applyIncrementalPaths(changedPaths, in: rootInfo)
                    }
                }
            #endif
            activeRoots[folder] = rootInfo
            verified[folder] = rootInfo
        }

        try? folderIndex.pruneInactiveRoots(keeping: Set(verified.keys))
        return verified
    }

    #if os(macOS)
        private func ensureWatcher(for rootInfo: VerifiedRoot) {
            if let existing = watchStreams[rootInfo.pin.path],
                existing.canonicalRoot == rootInfo.canonicalPath, existing.pin == rootInfo.pin
            {
                return
            }
            watchStreams[rootInfo.pin.path]?.stop()
            watchStreams[rootInfo.pin.path] = FolderWatchStream(
                owner: self, rootPath: rootInfo.pin.path, canonicalRoot: rootInfo.canonicalPath, pin: rootInfo.pin)
        }

        private func drainPendingEvents(for root: String) {
            guard let rootInfo = activeRoots[root], let stream = watchStreams[root] else { return }
            guard let currentStamp = DirectoryStamp.capture(at: root),
                currentStamp.device == rootInfo.pin.device, currentStamp.inode == rootInfo.pin.inode
            else {
                teardownRoot(root, removeFromIndex: true)
                return
            }
            let (paths, needsRescan) = stream.takePending()
            let updatedRoot = VerifiedRoot(
                pin: rootInfo.pin, canonicalPath: rootInfo.canonicalPath,
                label: rootInfo.label, folderStamp: currentStamp)
            activeRoots[root] = updatedRoot
            if needsRescan {
                reconcileRoot(updatedRoot)
            } else if !paths.isEmpty {
                applyIncrementalPaths(paths, in: updatedRoot)
            }
        }
    #endif

    private func pruneRemovedRoots(keeping activeSet: Set<String>) {
        sessionPins = sessionPins.filter { activeSet.contains($0.key) }
        let removed = activeRoots.keys.filter { !activeSet.contains($0) }
        for root in removed {
            teardownRoot(root, removeFromIndex: true)
        }
    }

    private func teardownRoot(_ root: String, removeFromIndex: Bool) {
        #if os(macOS)
            watchStreams.removeValue(forKey: root)?.stop()
        #else
            subdirectoryStamps.removeValue(forKey: root)
        #endif
        let canonicalRoot = activeRoots.removeValue(forKey: root)?.canonicalPath ?? Self.canonicalPath(root)
        // Evict cache entries for both the logical root path and canonical path.
        let logicalPrefix = root.hasSuffix("/") ? root : root + "/"
        let canonicalPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        bodyCache = bodyCache.filter {
            !($0.key == root || $0.key.hasPrefix(logicalPrefix) || $0.key == canonicalRoot
                || $0.key.hasPrefix(canonicalPrefix))
        }
        bodyCacheOrder.removeAll {
            $0 == root || $0.hasPrefix(logicalPrefix) || $0 == canonicalRoot || $0.hasPrefix(canonicalPrefix)
        }
        if removeFromIndex {
            try? folderIndex.removeRoot(root)
        }
    }

    /// Full root manifest reconciliation: enumerates real directories/files and reads ONLY new or changed files.
    private func reconcileRoot(_ rootInfo: VerifiedRoot) {
        scanCount += 1
        let rootPath = rootInfo.pin.path
        let existingStamps = (try? folderIndex.manifestStamps(for: rootPath)) ?? [:]
        var seenPaths = Set<String>()
        var subStamps: [(path: String, stamp: DirectoryStamp)] = []
        var upserts: [ExternalFolderIndex.UpsertItem] = []

        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let keySet = Set(keys)

        if let enumerator = FileManager.default.enumerator(
            at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        {
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: keySet)
                if values?.isSymbolicLink == true {
                    enumerator.skipDescendants()
                    continue
                }
                if values?.isDirectory == true {
                    if let subStamp = DirectoryStamp.capture(at: url.path) {
                        subStamps.append((path: url.path, stamp: subStamp))
                    } else {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard values?.isRegularFile == true,
                    Self.extensions.contains(url.pathExtension.lowercased()),
                    let stamp = MemoryFileStamp.of(path: url.path)
                else { continue }
                let path = url.path
                guard seenPaths.insert(path).inserted else { continue }
                if existingStamps[path] == stamp { continue }
                guard let loaded = loadScrubbedFile(at: path, verifiedRoot: rootInfo.canonicalPath) else { continue }
                let id = "ext-" + MemoryVault.sha256Hex(Data(path.utf8)).prefix(16)
                upserts.append(
                    ExternalFolderIndex.UpsertItem(
                        id: id, root: rootPath, path: path, folderLabel: rootInfo.label,
                        title: loaded.title, excerpt: loaded.excerpt, body: loaded.scrubbedBody,
                        stamp: loaded.stamp))
            }
        }

        let deletedPaths = existingStamps.keys.filter { !seenPaths.contains($0) }
        #if !os(macOS)
            subdirectoryStamps[rootPath] = subStamps
        #endif

        let storedRoot = try? folderIndex.rootRecord(for: rootPath)
        let rootRecordNeedsUpdate =
            storedRoot?.device != rootInfo.pin.device
            || storedRoot?.inode != rootInfo.pin.inode
            || storedRoot?.label != rootInfo.label
            || storedRoot?.lastScanNanoseconds != rootInfo.folderStamp.modifiedNanoseconds
        guard !deletedPaths.isEmpty || !upserts.isEmpty || rootRecordNeedsUpdate else { return }

        try? folderIndex.inTransaction {
            for path in deletedPaths {
                evictCachedBody(for: path)
                try folderIndex.removeFile(path: path)
            }
            for item in upserts {
                fileIndexCount += 1
                try folderIndex.upsertFile(item)
            }
            try folderIndex.upsertRoot(
                ExternalFolderIndex.RootRecord(
                    root: rootPath, device: rootInfo.pin.device, inode: rootInfo.pin.inode,
                    label: rootInfo.label, lastScanNanoseconds: rootInfo.folderStamp.modifiedNanoseconds))
        }
    }

    /// Incrementally updates only the paths reported by FSEvents without rescanning unchanged files.
    private func applyIncrementalPaths(_ paths: Set<String>, in rootInfo: VerifiedRoot) {
        incrementalUpdateCount += 1
        let rootPath = rootInfo.pin.path
        let existingStamps = (try? folderIndex.manifestStamps(for: rootPath)) ?? [:]
        var toRemoveSubtree: [String] = []
        var toUpsert: [ExternalFolderIndex.UpsertItem] = []

        for path in paths.sorted() {
            if path == rootInfo.canonicalPath || path == rootPath { continue }
            if Self.hasSymlinkComponent(path: path, under: rootInfo.canonicalPath) {
                toRemoveSubtree.append(path)
                continue
            }
            var st = stat()
            guard lstat(path, &st) == 0 else {
                toRemoveSubtree.append(path)
                continue
            }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                toRemoveSubtree.append(path)
                continue
            }
            if mode == S_IFDIR {
                collectFiles(under: path, rootInfo: rootInfo, existingStamps: existingStamps, into: &toUpsert)
                continue
            }
            guard mode == S_IFREG else {
                toRemoveSubtree.append(path)
                continue
            }
            let url = URL(fileURLWithPath: path)
            guard Self.extensions.contains(url.pathExtension.lowercased()),
                let stamp = MemoryFileStamp.of(path: path)
            else { continue }
            if existingStamps[path] == stamp { continue }
            guard let loaded = loadScrubbedFile(at: path, verifiedRoot: rootInfo.canonicalPath) else {
                toRemoveSubtree.append(path)
                continue
            }
            let id = "ext-" + MemoryVault.sha256Hex(Data(path.utf8)).prefix(16)
            toUpsert.append(
                ExternalFolderIndex.UpsertItem(
                    id: id, root: rootPath, path: path, folderLabel: rootInfo.label,
                    title: loaded.title, excerpt: loaded.excerpt, body: loaded.scrubbedBody,
                    stamp: loaded.stamp))
        }

        guard !toRemoveSubtree.isEmpty || !toUpsert.isEmpty else { return }
        try? folderIndex.inTransaction {
            for path in toRemoveSubtree {
                let prefix = path.hasSuffix("/") ? path : path + "/"
                bodyCache = bodyCache.filter { !($0.key == path || $0.key.hasPrefix(prefix)) }
                bodyCacheOrder.removeAll { $0 == path || $0.hasPrefix(prefix) }
                try folderIndex.removePathOrSubtree(path: path, root: rootPath)
            }
            for item in toUpsert {
                fileIndexCount += 1
                try folderIndex.upsertFile(item)
            }
            try folderIndex.upsertRoot(
                ExternalFolderIndex.RootRecord(
                    root: rootPath, device: rootInfo.pin.device, inode: rootInfo.pin.inode,
                    label: rootInfo.label, lastScanNanoseconds: rootInfo.folderStamp.modifiedNanoseconds))
        }
    }

    private func collectFiles(
        under directory: String, rootInfo: VerifiedRoot,
        existingStamps: [String: MemoryFileStamp],
        into upserts: inout [ExternalFolderIndex.UpsertItem]
    ) {
        let dirURL = URL(fileURLWithPath: directory, isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let keySet = Set(keys)
        guard
            let enumerator = FileManager.default.enumerator(
                at: dirURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { return }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: keySet)
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values?.isDirectory == true {
                if DirectoryStamp.capture(at: url.path) == nil {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true,
                Self.extensions.contains(url.pathExtension.lowercased()),
                let stamp = MemoryFileStamp.of(path: url.path),
                existingStamps[url.path] != stamp,
                let loaded = loadScrubbedFile(at: url.path, verifiedRoot: rootInfo.canonicalPath)
            else { continue }
            let id = "ext-" + MemoryVault.sha256Hex(Data(url.path.utf8)).prefix(16)
            upserts.append(
                ExternalFolderIndex.UpsertItem(
                    id: id, root: rootInfo.pin.path, path: url.path, folderLabel: rootInfo.label,
                    title: loaded.title, excerpt: loaded.excerpt, body: loaded.scrubbedBody,
                    stamp: loaded.stamp))
        }
    }

    #if !os(macOS)
        private func isSubdirectoryTreeCurrent(
            root: String, currentStamp: DirectoryStamp, previous: VerifiedRoot
        ) -> Bool {
            guard previous.folderStamp == currentStamp else { return false }
            guard let subStamps = subdirectoryStamps[root] else { return false }
            for (path, stamp) in subStamps where DirectoryStamp.capture(at: path) != stamp {
                return false
            }
            return true
        }
    #endif

    // MARK: - Private - Security & File Loading

    private func loadPersistedPins(
        explicit: [String: ExternalMemoryRootPin]?, defaults: UserDefaults?, suiteName: String?
    ) -> [String: ExternalMemoryRootPin] {
        if let explicit { return explicit }
        guard let defaults else { return [:] }
        let suiteKey =
            suiteName
            ?? ExternalMemoryPreferences.defaultsSuiteName(
                isolatedSession: getenv("OHM_ISOLATED_SESSION").map { String(cString: $0) },
                persistenceID: getenv("OHM_ISOLATED_PERSISTENCE_ID").map { String(cString: $0) })
        let rawData = defaults.data(forKey: ExternalMemoryPreferences.pinsKey)
        if let cached = pinsCache, cached.suiteKey == suiteKey, cached.data == rawData {
            return cached.pins
        }
        let decoded =
            rawData.flatMap { try? JSONDecoder().decode([String: ExternalMemoryRootPin].self, from: $0) } ?? [:]
        pinsCache = (suiteKey: suiteKey, data: rawData, pins: decoded)
        return decoded
    }

    private func verifyRootPin(
        for folder: String, current: DirectoryStamp,
        persistedPins: [String: ExternalMemoryRootPin], persistTo defaults: UserDefaults?
    ) -> ExternalMemoryRootPin? {
        let pin = ExternalMemoryRootPin(path: folder, device: current.device, inode: current.inode)
        if let expected = persistedPins[folder] {
            return expected.device == current.device && expected.inode == current.inode ? pin : nil
        }
        if let expected = sessionPins[folder] {
            return expected.device == current.device && expected.inode == current.inode ? pin : nil
        }
        sessionPins[folder] = pin
        if let defaults {
            ExternalMemoryPreferences.persistPin(pin, for: folder, to: defaults)
            pinsCache = nil
        }
        return pin
    }

    private func loadScrubbedFile(at path: String, verifiedRoot: String) -> LoadedFile? {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
            Self.isDescriptorInsideRoot(fd: fd, verifiedRoot: verifiedRoot)
        else { return nil }
        let stamp = MemoryFileStamp(
            device: Int64(st.st_dev), inode: Int64(st.st_ino), size: Int64(st.st_size),
            modifiedNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
            changedNanoseconds: Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec))

        if let cached = cachedBody(for: path, stamp: stamp) {
            let preview = Self.excerpt(from: cached.scrubbedBody, matching: [])
            return LoadedFile(stamp: stamp, title: cached.title, scrubbedBody: cached.scrubbedBody, excerpt: preview)
        }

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
        let scrubbedTitle = MemoryRiskScanner.scrubSecrets(title).scrubbed
        cacheBody(CachedBody(stamp: stamp, title: scrubbedTitle, scrubbedBody: body), for: path)
        let preview = Self.excerpt(from: body, matching: [])
        return LoadedFile(stamp: stamp, title: scrubbedTitle, scrubbedBody: body, excerpt: preview)
    }

    private func cachedBody(for path: String, stamp: MemoryFileStamp) -> CachedBody? {
        guard let cached = bodyCache[path], cached.stamp == stamp else { return nil }
        if let idx = bodyCacheOrder.firstIndex(of: path) {
            bodyCacheOrder.remove(at: idx)
            bodyCacheOrder.append(path)
        }
        return cached
    }

    private func cacheBody(_ entry: CachedBody, for path: String) {
        bodyCache[path] = entry
        if let idx = bodyCacheOrder.firstIndex(of: path) {
            bodyCacheOrder.remove(at: idx)
        }
        bodyCacheOrder.append(path)
        while bodyCacheOrder.count > Self.maxCachedBodies {
            let evicted = bodyCacheOrder.removeFirst()
            bodyCache.removeValue(forKey: evicted)
        }
    }

    private func evictCachedBody(for path: String) {
        bodyCache.removeValue(forKey: path)
        if let idx = bodyCacheOrder.firstIndex(of: path) {
            bodyCacheOrder.remove(at: idx)
        }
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
