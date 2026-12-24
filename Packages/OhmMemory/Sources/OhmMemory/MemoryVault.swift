import CryptoKit
import Darwin
import Foundation
import OhmCore

public struct MemorySearchHit: Sendable, Equatable, Codable {
    public let relativePath: String
    public let section: String
    public let blockID: String
    public let snippet: String
    public let rank: Double
}

public enum MemoryVaultError: Error, Sendable, Equatable {
    case invalidRelativePath(String)
}

/// Abstracted I/O backend so tests can inject a storage spy verifying zero I/O in Private Space.
public protocol MemoryVaultIO: Sendable {
    func fileExists(at url: URL) -> Bool
    func createDirectory(at url: URL) throws
    func readData(at url: URL) throws -> Data
    func writeData(_ data: Data, to url: URL) throws
    func removeItem(at url: URL) throws
    func listFiles(under root: URL) throws -> [URL]
}

public struct DiskMemoryVaultIO: MemoryVaultIO {
    public let rootDirectory: URL?

    public init(rootDirectory: URL? = nil) {
        self.rootDirectory = rootDirectory?.standardizedFileURL
    }

    public func fileExists(at url: URL) -> Bool {
        guard (try? validateNoSymlinks(at: url)) != nil else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func createDirectory(at url: URL) throws {
        try validateNoSymlinks(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func readData(at url: URL) throws -> Data {
        try validateNoSymlinks(at: url)
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ELOOP || errno == ENOENT {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
            throw CocoaError(.fileReadUnknown)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return try handle.readToEnd() ?? Data()
    }

    public func writeData(_ data: Data, to url: URL) throws {
        try validateNoSymlinks(at: url)
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        var st = stat()
        if lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            throw MemoryVaultError.invalidRelativePath(url.path)
        }
        try data.write(to: url, options: [.atomic])
    }

    public func removeItem(at url: URL) throws {
        try validateNoSymlinks(at: url)
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    public func listFiles(under root: URL) throws -> [URL] {
        try validateNoSymlinks(at: root)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            var st = stat()
            if lstat(fileURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                enumerator.skipDescendants()
                continue
            }
            if values?.isRegularFile == true {
                results.append(fileURL)
            }
        }
        return results
    }

    private func validateNoSymlinks(at url: URL) throws {
        if url.path.contains("\0") {
            throw MemoryVaultError.invalidRelativePath(url.path)
        }
        if let rootDirectory {
            try MemoryVault.assertNoSymlinks(under: rootDirectory, to: url)
        } else {
            var st = stat()
            if lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(url.path)
            }
        }
    }
}

/// Sovereign Markdown Memory Vault with the v1 files' `^block-id` cards, read only, v2 notes,
/// proposals that wait for the person, a SHA-256 approval ledger, and a Private Space zero-I/O wall.
public actor MemoryVault {
    public let rootDirectory: URL
    let io: any MemoryVaultIO
    let searchIndex: MemorySearchIndex?
    let nowProvider: @Sendable () -> Date
    var indexTail: Task<Void, any Error>?
    var isRebuildingIndex = false
    /// Approval ledger, loaded on first v2 use and dropped by `relieveMemoryPressure()`.
    var approvalLedger: MemoryApprovalLedger?

    public static var defaultRootDirectory: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        return
            base
            .appendingPathComponent("Ohm", isDirectory: true)
            .appendingPathComponent("memory", isDirectory: true)
    }

    public init(
        rootDirectory: URL = MemoryVault.defaultRootDirectory,
        io: any MemoryVaultIO = DiskMemoryVaultIO(),
        searchIndex: MemorySearchIndex? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        let stdRoot = rootDirectory.standardizedFileURL
        self.rootDirectory = stdRoot
        if let diskIO = io as? DiskMemoryVaultIO, diskIO.rootDirectory == nil {
            self.io = DiskMemoryVaultIO(rootDirectory: stdRoot)
        } else {
            self.io = io
        }
        self.searchIndex = searchIndex
        self.nowProvider = nowProvider
    }

    // MARK: - Reading & Searching Verified Memories

    /// Lists accepted Markdown files (never `quarantine/`, `routines/`, or `.index/`).
    public func listFiles(isPrivateSpace: Bool) throws -> [String] {
        guard !isPrivateSpace else { return [] }
        try Self.assertNoSymlinks(under: rootDirectory, to: rootDirectory)
        let urls = try io.listFiles(under: rootDirectory)
        return urls.compactMap { url in
            guard url.pathExtension == "md" else { return nil }
            let rel = relativePath(for: url)
            guard !Self.isExcludedPath(rel) else { return nil }
            return rel
        }.sorted()
    }

    public func readFile(relativePath: String, isPrivateSpace: Bool) throws -> String? {
        guard !isPrivateSpace else { return nil }
        let safePath = try validateMainRelativePath(relativePath)
        let url = rootDirectory.appendingPathComponent(safePath)
        try Self.assertNoSymlinks(under: rootDirectory, to: url)
        guard io.fileExists(at: url) else { return nil }
        let data = try io.readData(at: url)
        return String(decoding: data, as: UTF8.self)
    }

    public func search(query: String, limit: Int = 10, isPrivateSpace: Bool) async throws -> [MemorySearchHit] {
        guard !isPrivateSpace else { return [] }
        guard let searchIndex else { return [] }
        return try await searchIndex.search(query: query, limit: limit, isPrivateSpace: false)
    }

    public static func isExcludedPath(_ relativePath: String) -> Bool {
        if relativePath.contains("\0") || relativePath.contains("\\") {
            return true
        }
        let rawSegments = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var normalized: [String] = []
        for seg in rawSegments {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." { return true }
            normalized.append(seg.lowercased())
        }
        guard let first = normalized.first else { return true }
        if MemoryNotePath.isV2Layout(normalized) { return true }
        return first == "quarantine" || first == "routines" || first == ".index"
            || (normalized.count == 1 && first == "manifest.sig.json")
    }

    /// `source` without a web address's user, password and secret-looking query values, so no note keeps them.
    static func redactedSource(_ source: String) -> String {
        guard var parts = URLComponents(string: source), parts.host != nil else { return source }
        let isSecret: (URLQueryItem) -> Bool = { item in
            let name = item.name.lowercased()
            return ["token", "secret", "password"].contains(where: name.contains)
                || ["key", "apikey", "api_key", "sig", "signature", "code"].contains(name)
        }
        guard parts.user != nil || parts.password != nil || parts.queryItems?.contains(where: isSecret) == true else {
            return source
        }
        parts.user = nil
        parts.password = nil
        parts.queryItems = parts.queryItems?.map { isSecret($0) ? URLQueryItem(name: $0.name, value: "REDACTED") : $0 }
        return parts.string ?? source
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return String(unsafeUninitializedCapacity: 64) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hexDigits[Int(byte >> 4)]
                buffer[index + 1] = hexDigits[Int(byte & 0x0F)]
                index += 2
            }
            return index
        }
    }

    public static func assertNoSymlinks(under rootDirectory: URL, to targetURL: URL) throws {
        let rootStd = rootDirectory.standardizedFileURL
        let targetStd = targetURL.standardizedFileURL
        if targetStd.path.contains("\0") {
            throw MemoryVaultError.invalidRelativePath(targetURL.path)
        }
        let rootPath = rootStd.path
        let targetPath = targetStd.path
        guard targetPath == rootPath || targetPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else {
            throw MemoryVaultError.invalidRelativePath(targetURL.path)
        }
        var rootStat = stat()
        if lstat(rootPath, &rootStat) == 0 && (rootStat.st_mode & S_IFMT) == S_IFLNK {
            throw MemoryVaultError.invalidRelativePath(rootPath)
        }
        if targetPath == rootPath { return }
        let relSuffix = String(targetPath.dropFirst(rootPath == "/" ? 1 : rootPath.count + 1))
        var cursor = rootStd
        for component in relSuffix.split(separator: "/").map(String.init) {
            cursor.appendPathComponent(component)
            var st = stat()
            if lstat(cursor.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw MemoryVaultError.invalidRelativePath(cursor.path)
            }
        }
    }

    public static func canonicalizeRelativePath(_ relativePath: String) throws -> String {
        guard !relativePath.contains("\0"),
            !relativePath.contains("\\"),
            !relativePath.hasPrefix("/")
        else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }
        let trimmed = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var components: [String] = []
        for seg in rawComponents {
            if seg.isEmpty || seg == ".." {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
            if seg == "." {
                continue
            }
            components.append(seg)
        }
        guard !components.isEmpty else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let canonical = components.joined(separator: "/")
        guard !isExcludedPath(canonical) else {
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }

        let isValidFilename: (String) -> Bool = { name in
            name.hasSuffix(".md") && name.count > 3 && !name.hasPrefix(".")
        }

        switch components.count {
        case 1:
            guard canonical == "MEMORY.md" || canonical == "USER.md" else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        case 2:
            guard components[0] == "sites" || components[0] == "episodic",
                isValidFilename(components[1])
            else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        case 3:
            guard components[0] == "entities",
                ["people", "projects", "orgs"].contains(components[1]),
                isValidFilename(components[2])
            else {
                throw MemoryVaultError.invalidRelativePath(relativePath)
            }
        default:
            throw MemoryVaultError.invalidRelativePath(relativePath)
        }
        return canonical
    }

    private func validateMainRelativePath(_ relativePath: String) throws -> String {
        try Self.canonicalizeRelativePath(relativePath)
    }

    func relativePath(for url: URL) -> String {
        let rootPath = rootDirectory.path.hasSuffix("/") ? rootDirectory.path : rootDirectory.path + "/"
        let filePath = url.standardizedFileURL.path
        if filePath.hasPrefix(rootPath) {
            return String(filePath.dropFirst(rootPath.count))
        }
        return url.lastPathComponent
    }
}
