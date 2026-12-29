import Darwin
import Foundation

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

/// Lazy, directory- and mtime-cached, strictly read-only `.md`/`.txt` index.
/// Bounded, symlink-safe, root-pinned, and secret-scrubbed.
actor ExternalMemoryIndex {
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

    private struct Entry: Sendable {
        let stamp: MemoryFileStamp
        let folderLabel, title, scrubbedBody: String
        let titleTokens, bodyTokens: Set<String>
    }

    private struct ScannedFile: Sendable {
        let path: String
        let id: String
        var stamp: MemoryFileStamp
        var entry: Entry
    }

    private struct FolderSnapshot: Sendable {
        let verifiedPin: ExternalMemoryRootPin
        let verifiedRoot: String
        let label: String
        let folderStamp: DirectoryStamp
        let subdirectoryStamps: [(path: String, stamp: DirectoryStamp)]
        var files: [ScannedFile]
        let wasTruncated: Bool
    }

    // MARK: - Static Variables

    static let maxFiles = 200
    static let maxFileBytes = 32_768
    static let maxExcerptChars = 480
    private static let extensions: Set<String> = ["md", "txt"]
    private static let stopwords: Set<String> = [
        "and", "are", "but", "for", "from", "has", "have", "how", "into", "not", "that", "the", "this", "was",
        "what", "when", "where", "who", "why", "will", "with", "you", "your",
    ]

    // MARK: - Variables

    private var cache: [String: Entry] = [:]
    private var sessionPins: [String: ExternalMemoryRootPin] = [:]
    private var folderSnapshots: [String: FolderSnapshot] = [:]
    private var pinsCache: (suiteKey: String, data: Data?, pins: [String: ExternalMemoryRootPin])?
    private(set) var scanCount = 0

    // MARK: - Actions

    func candidates(
        in folders: [String], query: String?, limit: Int,
        pins: [String: ExternalMemoryRootPin]? = nil,
        defaultsSuite: String? = nil
    ) -> [MemoryRouteCandidate] {
        guard limit > 0, let query else { return [] }
        let terms = Self.tokens(in: query)
        guard !terms.isEmpty else { return [] }
        var scored: [(candidate: MemoryRouteCandidate, score: Double)] = []
        for file in files(in: folders, pins: pins, defaultsSuite: defaultsSuite) {
            let entry = file.entry
            let titleHits = terms.intersection(entry.titleTokens).count
            let bodyHits = terms.intersection(entry.bodyTokens).count
            guard titleHits > 0 || bodyHits > 0 else { continue }
            let overlap = terms.intersection(entry.titleTokens.union(entry.bodyTokens)).count
            let coverage = Double(overlap) / Double(terms.count)
            let score = Double(titleHits) * 3.0 + Double(bodyHits) + coverage * 2.0
            scored.append((Self.candidate(file, matching: terms, score: score), score))
        }
        return scored.sorted { ($0.score, $1.candidate.id) > ($1.score, $0.candidate.id) }
            .prefix(limit).map(\.candidate)
    }

    /// Every note in `folders`, newest first.
    func notes(in folders: [String], limit: Int) -> [MemoryRouteCandidate] {
        files(in: folders).map { Self.candidate($0, matching: [], score: 0) }
            .sorted { ($0.updatedAt, $1.id) > ($1.updatedAt, $0.id) }.prefix(limit).map(\.self)
    }

    func note(id: String, in folders: [String]) -> (title: String, path: String, body: String)? {
        files(in: folders).first { $0.id == id }.map { ($0.entry.title, $0.path, $0.entry.scrubbedBody) }
    }

    private static func candidate(
        _ file: ScannedFile, matching terms: Set<String>, score: Double
    ) -> MemoryRouteCandidate {
        let excerpt = excerpt(from: file.entry.scrubbedBody, matching: terms)
        return MemoryRouteCandidate(
            id: file.id, owner: .shared, file: file.path, title: file.entry.title,
            scopeLabel: "Notes · \(file.entry.folderLabel)", kind: "note", excerpt: excerpt,
            tokenCost: MemoryRouter.estimatedTokens(excerpt), pin: false,
            updatedAt: Double(file.stamp.modifiedNanoseconds) / 1e9, hitCount: 0, stamp: file.stamp,
            reason: .lexicalBM25, lexicalRank: -score, isExternal: true, verifiedOnDisk: true)
    }

    /// The readable notes of `folders` as they are on disk now, rescanning only what changed.
    private func files(
        in folders: [String], pins: [String: ExternalMemoryRootPin]? = nil, defaultsSuite: String? = nil
    ) -> [ScannedFile] {
        guard !folders.isEmpty else { return [] }
        let targetDefaults =
            defaultsSuite.flatMap { UserDefaults(suiteName: $0) }
            ?? (pins == nil ? ExternalMemoryPreferences.sharedDefaults : nil)
        let persistedPins = loadPersistedPins(explicit: pins, defaults: targetDefaults, suiteName: defaultsSuite)
        let activeFolders = Set(folders)
        sessionPins = sessionPins.filter { activeFolders.contains($0.key) }
        folderSnapshots = folderSnapshots.filter { activeFolders.contains($0.key) }

        var seen = Set<String>()
        var files: [ScannedFile] = []
        for folder in folders {
            guard seen.count < Self.maxFiles else { break }
            guard let currentDirStamp = DirectoryStamp.capture(at: folder),
                let verifiedPin = verifyRootPin(
                    for: folder, current: currentDirStamp, persistedPins: persistedPins, persistTo: targetDefaults)
            else {
                folderSnapshots.removeValue(forKey: folder)
                continue
            }
            let remainingBudget = Self.maxFiles - seen.count
            let snapshot: FolderSnapshot
            if let existing = folderSnapshots[folder],
                isSnapshotCurrent(existing, pin: verifiedPin, folderStamp: currentDirStamp, budget: remainingBudget)
            {
                snapshot = refreshSnapshotFiles(existing, seen: &seen)
            } else {
                snapshot = scanFolder(
                    verifiedPin: verifiedPin, folderStamp: currentDirStamp, seen: &seen)
            }
            folderSnapshots[folder] = snapshot
            files += snapshot.files
        }
        cache = cache.filter { seen.contains($0.key) }
        return files
    }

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

    private func isSnapshotCurrent(
        _ snapshot: FolderSnapshot, pin: ExternalMemoryRootPin, folderStamp: DirectoryStamp, budget: Int
    ) -> Bool {
        guard snapshot.verifiedPin == pin, snapshot.folderStamp == folderStamp else { return false }
        if snapshot.wasTruncated && snapshot.files.count < budget { return false }
        for (subPath, subStamp) in snapshot.subdirectoryStamps {
            guard DirectoryStamp.capture(at: subPath) == subStamp else { return false }
        }
        return true
    }

    private func refreshSnapshotFiles(_ snapshot: FolderSnapshot, seen: inout Set<String>) -> FolderSnapshot {
        var updated: [ScannedFile] = []
        updated.reserveCapacity(snapshot.files.count)
        for var file in snapshot.files {
            guard seen.count < Self.maxFiles else { break }
            guard let freshStamp = MemoryFileStamp.of(path: file.path) else { continue }
            guard seen.insert(file.path).inserted else { continue }
            if freshStamp != file.stamp {
                guard
                    let reloaded = loadEntry(
                        url: URL(fileURLWithPath: file.path), verifiedRoot: snapshot.verifiedRoot,
                        label: snapshot.label, stamp: freshStamp)
                else { continue }
                file.stamp = freshStamp
                file.entry = reloaded
            }
            updated.append(file)
        }
        var next = snapshot
        next.files = updated
        return next
    }

    private func scanFolder(
        verifiedPin: ExternalMemoryRootPin, folderStamp: DirectoryStamp, seen: inout Set<String>
    ) -> FolderSnapshot {
        scanCount += 1
        let verifiedRoot = Self.canonicalPath(verifiedPin.path)
        let root = URL(fileURLWithPath: verifiedPin.path, isDirectory: true)
        let label = root.lastPathComponent.isEmpty ? "Notes" : root.lastPathComponent
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
        let keySet = Set(keys)
        var subdirectoryStamps: [(path: String, stamp: DirectoryStamp)] = []
        var files: [ScannedFile] = []
        var wasTruncated = false
        if let it = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        {
            for case let url as URL in it {
                if seen.count >= Self.maxFiles {
                    wasTruncated = true
                    break
                }
                let values = try? url.resourceValues(forKeys: keySet)
                if values?.isSymbolicLink == true {
                    it.skipDescendants()
                    continue
                }
                if values?.isDirectory == true {
                    if let subStamp = DirectoryStamp.capture(at: url.path) {
                        subdirectoryStamps.append((path: url.path, stamp: subStamp))
                    } else {
                        it.skipDescendants()
                    }
                    continue
                }
                guard values?.isRegularFile == true, Self.extensions.contains(url.pathExtension.lowercased()),
                    let stamp = MemoryFileStamp.of(path: url.path), seen.insert(url.path).inserted,
                    let entry = loadEntry(url: url, verifiedRoot: verifiedRoot, label: label, stamp: stamp)
                else { continue }
                let id = "ext-" + MemoryVault.sha256Hex(Data(url.path.utf8)).prefix(16)
                files.append(ScannedFile(path: url.path, id: id, stamp: stamp, entry: entry))
            }
        }
        return FolderSnapshot(
            verifiedPin: verifiedPin, verifiedRoot: verifiedRoot, label: label,
            folderStamp: folderStamp, subdirectoryStamps: subdirectoryStamps, files: files, wasTruncated: wasTruncated)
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

    private func loadEntry(url: URL, verifiedRoot: String, label: String, stamp: MemoryFileStamp) -> Entry? {
        if let existing = cache[url.path], existing.stamp == stamp { return existing }
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
            Self.isDescriptorInsideRoot(fd: fd, verifiedRoot: verifiedRoot)
        else { return nil }
        var buffer = [UInt8](repeating: 0, count: Self.maxFileBytes)
        let count = Darwin.read(fd, &buffer, Self.maxFileBytes)
        guard count > 0 else { return nil }
        let body = MemoryRiskScanner.scrubSecrets(String(decoding: buffer.prefix(count), as: UTF8.self)).scrubbed
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        let heading = body.split(separator: "\n", maxSplits: 6)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("#") }
            .map { String($0.drop(while: { $0 == "#" || $0 == " " }).prefix(120)) }
        let title = heading.flatMap { $0.isEmpty ? nil : $0 } ?? url.deletingPathExtension().lastPathComponent
        let scrubbedTitle = MemoryRiskScanner.scrubSecrets(title).scrubbed
        let entry = Entry(
            stamp: stamp, folderLabel: label, title: scrubbedTitle, scrubbedBody: body,
            titleTokens: Self.tokens(in: scrubbedTitle), bodyTokens: Self.tokens(in: body))
        cache[url.path] = entry
        return entry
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
