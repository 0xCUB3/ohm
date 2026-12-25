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
    public static var sharedDefaults: UserDefaults { UserDefaults(suiteName: "app.ohm.browser") ?? .standard }

    // MARK: - Actions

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

/// Lazy, mtime-cached, strictly read-only `.md`/`.txt` index. Bounded, symlink-safe, root-pinned, and secret-scrubbed.
actor ExternalMemoryIndex {
    private struct Entry: Sendable {
        let stamp: MemoryFileStamp
        let folderLabel, title, scrubbedBody: String
        let titleTokens, bodyTokens: Set<String>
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

    // MARK: - Actions

    func candidates(
        in folders: [String], query: String?, limit: Int,
        pins: [String: ExternalMemoryRootPin]? = nil,
        defaultsSuite: String? = nil
    ) -> [MemoryRouteCandidate] {
        guard !folders.isEmpty, limit > 0, let query else { return [] }
        let terms = Self.tokens(in: query)
        guard !terms.isEmpty else { return [] }

        let targetDefaults =
            defaultsSuite.flatMap { UserDefaults(suiteName: $0) }
            ?? (pins == nil ? ExternalMemoryPreferences.sharedDefaults : nil)
        let persistedPins = pins ?? ExternalMemoryPreferences.loadPins(from: targetDefaults ?? .standard)
        let activeFolders = Set(folders)
        sessionPins = sessionPins.filter { activeFolders.contains($0.key) }

        var seen = Set<String>()
        var scored: [(candidate: MemoryRouteCandidate, score: Double)] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        for folder in folders {
            guard seen.count < Self.maxFiles else { break }
            guard
                let verifiedPin = verifyRootPin(
                    for: folder, persistedPins: persistedPins, persistTo: targetDefaults)
            else { continue }
            let verifiedRoot = Self.canonicalPath(verifiedPin.path)
            let root = URL(fileURLWithPath: verifiedPin.path, isDirectory: true)
            let label = root.lastPathComponent.isEmpty ? "Notes" : root.lastPathComponent
            guard
                let it = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            else { continue }
            for case let url as URL in it {
                guard seen.count < Self.maxFiles else { break }
                let values = try? url.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true {
                    it.skipDescendants()
                    continue
                }
                guard values?.isRegularFile == true, Self.extensions.contains(url.pathExtension.lowercased()),
                    let stamp = MemoryFileStamp.of(path: url.path), seen.insert(url.path).inserted,
                    let entry = loadEntry(url: url, verifiedRoot: verifiedRoot, label: label, stamp: stamp)
                else { continue }
                let titleHits = terms.intersection(entry.titleTokens).count
                let bodyHits = terms.intersection(entry.bodyTokens).count
                guard titleHits > 0 || bodyHits > 0 else { continue }
                let overlap = terms.intersection(entry.titleTokens.union(entry.bodyTokens)).count
                let coverage = Double(overlap) / Double(terms.count)
                let score = Double(titleHits) * 3.0 + Double(bodyHits) + coverage * 2.0
                let excerpt = Self.excerpt(from: entry.scrubbedBody, matching: terms)
                scored.append(
                    (
                        MemoryRouteCandidate(
                            id: "ext-" + MemoryVault.sha256Hex(Data(url.path.utf8)).prefix(16), owner: .shared,
                            file: url.path, title: entry.title, scopeLabel: "Notes · \(entry.folderLabel)",
                            kind: "note", excerpt: excerpt, tokenCost: MemoryRouter.estimatedTokens(excerpt),
                            pin: false, updatedAt: Double(stamp.modifiedNanoseconds) / 1e9, hitCount: 0,
                            stamp: stamp, reason: .lexicalBM25, lexicalRank: -score, isExternal: true),
                        score
                    ))
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        return scored.sorted { ($0.score, $1.candidate.id) > ($1.score, $0.candidate.id) }
            .prefix(limit).map(\.candidate)
    }

    private func verifyRootPin(
        for folder: String, persistedPins: [String: ExternalMemoryRootPin], persistTo defaults: UserDefaults?
    ) -> ExternalMemoryRootPin? {
        guard let current = ExternalMemoryRootPin.capture(at: folder) else { return nil }
        if let expected = persistedPins[folder] {
            return expected.device == current.device && expected.inode == current.inode ? current : nil
        }
        if let expected = sessionPins[folder] {
            return expected.device == current.device && expected.inode == current.inode ? current : nil
        }
        sessionPins[folder] = current
        if let defaults { ExternalMemoryPreferences.persistPin(current, for: folder, to: defaults) }
        return current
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
