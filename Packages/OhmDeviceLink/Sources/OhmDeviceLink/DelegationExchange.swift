import Foundation

// MARK: - Constants & Validation

/// Wire contract for exact-commit multi-Mac Git delegation over Device Link.
///
/// Reuses the existing `"agents"` capability with `.approve` scope and transfers incremental
/// Git bundles in bounded chunks (<= 512 KiB per chunk, <= 32 MiB per bundle).
public enum DelegatedGitWire {
    // MARK: - Static Variables

    public static let version = 1
    public static let capabilityID = "agents"
    public static let prepareMethod = "git.syncBase"
    public static let uploadChunkMethod = "git.syncBaseChunk"
    public static let fetchResultMethod = "git.fetchResult"
    public static let fetchResultChunkMethod = "git.fetchResultChunk"
    public static let maxChunkBytes = 512 * 1024
    public static let maxBundleBytes = 32 * 1024 * 1024
    public static let maxKnownCommits = 16
    public static let resultRefPrefix = "refs/ohm/results/"
    public static let baseRefPrefix = "refs/ohm/base/"
    private static let allowedRefPrefix = "refs/ohm/"

    public static let methods: Set<String> = [
        prepareMethod, uploadChunkMethod, fetchResultMethod, fetchResultChunkMethod,
    ]

    // MARK: - Actions - Validation

    /// Returns true strictly for 40-character lowercase hexadecimal Git commit SHAs.
    public static func isValidCommitSHA(_ sha: String) -> Bool {
        guard sha.utf8.count == 40 else { return false }
        return sha.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66)
        }
    }

    /// Returns true strictly for safe namespaced target refs under `refs/ohm/`.
    public static func isValidOhmRef(_ refName: String) -> Bool {
        guard refName.hasPrefix(allowedRefPrefix), refName.count > allowedRefPrefix.count else { return false }
        return hasSafeRefSyntax(refName)
    }

    /// Returns true strictly for safe Git ref syntax without traversal, lock suffixes, or option prefixes.
    public static func hasSafeRefSyntax(_ ref: String) -> Bool {
        guard !ref.isEmpty, !ref.hasPrefix("-"), !ref.hasPrefix("/"), !ref.hasSuffix("/") else { return false }
        guard !ref.contains(".."), !ref.contains("//"), !ref.contains("@{") else { return false }
        let allowed = ref.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D || byte == 0x2E
                || byte == 0x2F || byte == 0x5F
        }
        guard allowed else { return false }
        return ref.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { component in
            !component.isEmpty && !component.hasPrefix(".") && !component.hasSuffix(".")
                && !component.hasSuffix(".lock")
        }
    }

    /// Canonical result ref imported on the coordinator repo for a delegated task.
    public static func resultRef(for taskID: UUID) -> String {
        resultRefPrefix + taskID.uuidString.lowercased()
    }

    /// Canonical staging ref imported on the destination repo before creating an exact-commit worktree.
    public static func baseRef(for taskID: UUID) -> String {
        baseRefPrefix + taskID.uuidString.lowercased()
    }
}

// MARK: - Wire DTOs

/// Repository identity shared across Macs without disclosing local paths or remote URLs.
public struct DelegatedRepoIdentity: Codable, Sendable, Equatable, Hashable {
    // MARK: - Variables

    public let repositoryFingerprint: String?
    public let rootCommitSHA: String?

    public var isEmpty: Bool {
        (repositoryFingerprint?.isEmpty ?? true) && (rootCommitSHA?.isEmpty ?? true)
    }

    // MARK: - Initializers

    public init(repositoryFingerprint: String? = nil, rootCommitSHA: String? = nil) {
        self.repositoryFingerprint = repositoryFingerprint
        self.rootCommitSHA = rootCommitSHA
    }
}

/// Request asking a paired Mac to match a local repository checkout, ensure `baseCommit` exists,
/// and optionally create an exact-commit worktree.
public struct DelegatedRepoSyncRequest: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let taskID: UUID
    public let identity: DelegatedRepoIdentity
    public let baseCommit: String
    public let workspacePath: String?
    public let createWorktree: Bool
    public let branch: String?
    /// Set on the follow-up call after uploading incremental bundle chunks for `transferID`.
    public let transferID: UUID?

    // MARK: - Initializers

    public init(
        taskID: UUID,
        identity: DelegatedRepoIdentity,
        baseCommit: String,
        workspacePath: String? = nil,
        createWorktree: Bool = true,
        branch: String? = nil,
        transferID: UUID? = nil
    ) {
        self.taskID = taskID
        self.identity = identity
        self.baseCommit = baseCommit
        self.workspacePath = workspacePath
        self.createWorktree = createWorktree
        self.branch = branch
        self.transferID = transferID
    }
}

/// Reply to `git.syncBase`.
public struct DelegatedRepoSyncResponse: Codable, Sendable, Equatable {
    // MARK: - Types

    public enum Status: String, Codable, Sendable, Equatable {
        case ready
        case needsBundle
        case noMatch
        case ambiguous
        case refused
    }

    // MARK: - Variables

    public let status: Status
    public let workspacePath: String?
    public let branch: String?
    public let baseCommit: String?
    /// Bound to the authenticated session when `status == .needsBundle`.
    public let transferID: UUID?
    /// Valid 40-char commit SHAs already present on the destination so the coordinator sends only missing deltas.
    public let knownCommits: [String]?
    public let message: String?

    // MARK: - Initializers

    public init(
        status: Status,
        workspacePath: String? = nil,
        branch: String? = nil,
        baseCommit: String? = nil,
        transferID: UUID? = nil,
        knownCommits: [String]? = nil,
        message: String? = nil
    ) {
        self.status = status
        self.workspacePath = workspacePath
        self.branch = branch
        self.baseCommit = baseCommit
        self.transferID = transferID
        self.knownCommits = knownCommits
        self.message = message
    }
}

/// Single chunk of an uploaded base Git bundle (<= 512 KiB).
public struct DelegatedBundleChunkRequest: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let transferID: UUID
    public let offset: Int
    public let data: Data
    public let isLast: Bool

    // MARK: - Initializers

    public init(transferID: UUID, offset: Int, data: Data, isLast: Bool) {
        self.transferID = transferID
        self.offset = offset
        self.data = data
        self.isLast = isLast
    }
}

/// Acknowledgement returned after persisting a bundle chunk.
public struct DelegatedBundleChunkAck: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let receivedBytes: Int

    // MARK: - Initializers

    public init(receivedBytes: Int) {
        self.receivedBytes = receivedBytes
    }
}

/// Request asking a destination Mac to export commits ahead of `baseCommit` from a delegated worktree.
public struct DelegatedResultExportRequest: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let taskID: UUID
    public let baseCommit: String
    public let workspacePath: String

    // MARK: - Initializers

    public init(taskID: UUID, baseCommit: String, workspacePath: String) {
        self.taskID = taskID
        self.baseCommit = baseCommit
        self.workspacePath = workspacePath
    }
}

/// Reply to `git.fetchResult`.
public struct DelegatedResultExportResponse: Codable, Sendable, Equatable {
    // MARK: - Types

    public enum Status: String, Codable, Sendable, Equatable {
        case exported
        case noChanges
        case refused
    }

    // MARK: - Variables

    public let status: Status
    public let transferID: UUID?
    public let headCommit: String?
    public let totalBytes: Int
    public let diffStat: String?
    public let message: String?

    // MARK: - Initializers

    public init(
        status: Status,
        transferID: UUID? = nil,
        headCommit: String? = nil,
        totalBytes: Int = 0,
        diffStat: String? = nil,
        message: String? = nil
    ) {
        self.status = status
        self.transferID = transferID
        self.headCommit = headCommit
        self.totalBytes = totalBytes
        self.diffStat = diffStat
        self.message = message
    }
}

/// Requests one slice of an exported result bundle.
public struct DelegatedResultChunkRequest: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let transferID: UUID
    public let offset: Int
    public let maxBytes: Int

    // MARK: - Initializers

    public init(transferID: UUID, offset: Int, maxBytes: Int = DelegatedGitWire.maxChunkBytes) {
        self.transferID = transferID
        self.offset = offset
        self.maxBytes = maxBytes
    }
}

/// Returns one slice of an exported result bundle.
public struct DelegatedResultChunkResponse: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let offset: Int
    public let data: Data
    public let eof: Bool

    // MARK: - Initializers

    public init(offset: Int, data: Data, eof: Bool) {
        self.offset = offset
        self.data = data
        self.eof = eof
    }
}

// MARK: - Client RPC Helpers

extension DeviceLinkClient {
    /// Matches a local checkout on the peer, checks commit availability, and creates an exact-commit worktree.
    public func prepareDelegatedRepo(_ request: DelegatedRepoSyncRequest) async throws -> DelegatedRepoSyncResponse {
        try await call(DelegatedGitWire.capabilityID, DelegatedGitWire.prepareMethod, request, timeout: 60.0)
    }

    /// Uploads a single chunk of a base Git bundle to the peer.
    public func uploadDelegatedBundleChunk(_ chunk: DelegatedBundleChunkRequest) async throws -> DelegatedBundleChunkAck
    {
        try await call(DelegatedGitWire.capabilityID, DelegatedGitWire.uploadChunkMethod, chunk, timeout: 60.0)
    }

    /// Requests an incremental result bundle export for commits ahead of `request.baseCommit`.
    public func exportDelegatedResult(
        _ request: DelegatedResultExportRequest
    ) async throws -> DelegatedResultExportResponse {
        try await call(DelegatedGitWire.capabilityID, DelegatedGitWire.fetchResultMethod, request, timeout: 60.0)
    }

    /// Downloads one chunk of an exported result bundle.
    public func fetchDelegatedResultChunk(
        _ request: DelegatedResultChunkRequest
    ) async throws -> DelegatedResultChunkResponse {
        try await call(DelegatedGitWire.capabilityID, DelegatedGitWire.fetchResultChunkMethod, request, timeout: 60.0)
    }

    /// Uploads `data` in chunks of at most `DelegatedGitWire.maxChunkBytes`, refusing bundles above 32 MiB.
    public func uploadDelegatedBundle(_ data: Data, transferID: UUID) async throws {
        guard !data.isEmpty else { throw DeviceLinkError.requestFailed("Git bundle is empty.") }
        guard data.count <= DelegatedGitWire.maxBundleBytes else {
            throw DeviceLinkError.frameTooLarge(size: data.count, max: DelegatedGitWire.maxBundleBytes)
        }
        var offset = 0
        while offset < data.count {
            let end = min(offset + DelegatedGitWire.maxChunkBytes, data.count)
            let chunkData = data.subdata(in: offset..<end)
            let isLast = end == data.count
            let ack = try await uploadDelegatedBundleChunk(
                DelegatedBundleChunkRequest(transferID: transferID, offset: offset, data: chunkData, isLast: isLast))
            guard ack.receivedBytes == end else {
                throw DeviceLinkError.requestFailed("Uploaded bundle chunk offset mismatch.")
            }
            offset = end
        }
    }

    /// Downloads an exported result bundle in bounded chunks, refusing payloads exceeding 32 MiB.
    public func downloadDelegatedBundle(transferID: UUID, expectedBytes: Int) async throws -> Data {
        guard expectedBytes > 0 else { return Data() }
        guard expectedBytes <= DelegatedGitWire.maxBundleBytes else {
            throw DeviceLinkError.frameTooLarge(size: expectedBytes, max: DelegatedGitWire.maxBundleBytes)
        }
        var assembled = Data()
        assembled.reserveCapacity(expectedBytes)
        while assembled.count < DelegatedGitWire.maxBundleBytes {
            let remaining = max(1, min(DelegatedGitWire.maxChunkBytes, expectedBytes - assembled.count))
            let chunk = try await fetchDelegatedResultChunk(
                DelegatedResultChunkRequest(transferID: transferID, offset: assembled.count, maxBytes: remaining))
            guard chunk.offset == assembled.count else {
                throw DeviceLinkError.requestFailed("Downloaded bundle chunk offset mismatch.")
            }
            guard assembled.count + chunk.data.count <= DelegatedGitWire.maxBundleBytes else {
                throw DeviceLinkError.frameTooLarge(
                    size: assembled.count + chunk.data.count, max: DelegatedGitWire.maxBundleBytes)
            }
            assembled.append(chunk.data)
            if chunk.eof {
                guard assembled.count == expectedBytes else {
                    throw DeviceLinkError.requestFailed("Downloaded bundle size mismatch.")
                }
                return assembled
            }
            if chunk.data.isEmpty {
                throw DeviceLinkError.requestFailed("Bundle download stalled with an empty chunk.")
            }
        }
        throw DeviceLinkError.frameTooLarge(size: assembled.count, max: DelegatedGitWire.maxBundleBytes)
    }
}
