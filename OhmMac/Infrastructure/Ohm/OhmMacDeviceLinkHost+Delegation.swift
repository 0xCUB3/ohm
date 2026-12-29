import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

/// Host-side state and Git bundle transfer orchestration for exact-commit multi-Mac delegation.
@MainActor
final class DelegatedRepoHost {
    // MARK: - Types

    struct AuthorizationCheck: Sendable {
        let isPeerActive: @MainActor @Sendable (_ peer: PeerContext) async -> Bool
        let isWorkspaceAllowed: @MainActor @Sendable (_ canonicalTopLevel: String) -> Bool
        let isTaskWorktreeAllowed:
            @MainActor @Sendable (_ taskID: UUID, _ canonicalWorktree: String, _ peer: PeerContext) -> Bool
        let approveTemporaryWorktree:
            @MainActor @Sendable (_ path: String) async -> (canonical: String, addedApproval: Bool)?
        let revokeTemporaryApproval: @MainActor @Sendable (_ canonical: String) -> Void
    }

    struct PreparedWorktree: Sendable {
        let path: String
        let branch: String
        let repoPath: String
        let baseCommit: String
        let peerID: UUID
        let peerFingerprint: String
        let sessionID: UUID
        let taskID: UUID
        let addedTemporaryApproval: Bool
        let createdAt: ContinuousClock.Instant
    }

    struct OwnedWorktree: Sendable {
        let taskID: UUID
        let canonicalPath: String
        let repoPath: String
        let baseCommit: String
        let peerID: UUID
        let peerFingerprint: String
    }

    private struct PendingUpload {
        let id: UUID
        let taskID: UUID
        let repoPath: String
        let baseCommit: String
        let peerID: UUID
        let peerFingerprint: String
        let sessionID: UUID
        let fileURL: URL
        var receivedBytes = 0
        var isComplete = false
        let createdAt = ContinuousClock.now
    }

    private struct PendingExport {
        let id: UUID
        let taskID: UUID
        let workspacePath: String
        let peerID: UUID
        let peerFingerprint: String
        let sessionID: UUID
        let data: Data
        let createdAt = ContinuousClock.now
    }

    private struct InFlightPreparation {
        let peerID: UUID
        let peerFingerprint: String
        let sessionID: UUID
        let taskID: UUID
        let task: Task<DelegatedRepoSyncResponse, Never>
    }

    // MARK: - Static Variables

    static let maxActiveUploads = 8
    static let maxActiveExports = 8
    static let maxPreparedWorktreesPerPeer = 8
    static let transferTTL: Duration = .seconds(600)
    static let preparedWorktreeTTL: Duration = .seconds(300)

    // MARK: - Variables

    private let preparedWorktreeTTL: Duration
    private var uploads: [UUID: PendingUpload] = [:]
    private var exports: [UUID: PendingExport] = [:]
    private var reservedExports = 0
    private var preparedWorktrees: [UUID: PreparedWorktree] = [:]
    private var ownedWorktrees: [UUID: OwnedWorktree] = [:]
    private var inFlightPreparations: [UUID: InFlightPreparation] = [:]
    private var cachedRootCommits: [String: String] = [:]
    private var cleanupTasks: Set<UUID> = []
    private var revokeApprovalHandler: (@MainActor @Sendable (String) -> Void)?

    // MARK: - Initializers

    init(preparedWorktreeTTL: Duration = DelegatedRepoHost.preparedWorktreeTTL) {
        self.preparedWorktreeTTL = preparedWorktreeTTL
    }

    // MARK: - Actions - Cache

    static func isManagedWorktreePath(_ path: String) -> Bool {
        if path.contains("/.ohm/worktrees/") { return true }
        let root = AgentWorktreeManager.canonicalPath(AgentWorktreeManager.defaultRoot.path)
        let canonical = AgentWorktreeManager.canonicalPath(path)
        return AgentWorktreeManager.isInsideOrEqual(canonical, root: root)
    }

    func rootCommitSHA(for path: String) -> String? { cachedRootCommits[path] }

    func ownedWorktree(for taskID: UUID) -> OwnedWorktree? { ownedWorktrees[taskID] }

    func cacheRootCommitSHA(for paths: [String]) async {
        for path in paths where cachedRootCommits[path] == nil {
            if let root = await WorkspaceFolderFacts.identity(of: path).rootCommitSHA {
                cachedRootCommits[path] = root
            }
        }
    }

    // MARK: - Actions - Lifecycle

    func handleSessionEnded(sessionID: UUID, peerID: UUID) {
        let droppedPreparations = inFlightPreparations.filter {
            $0.value.sessionID == sessionID || $0.value.peerID == peerID
        }
        for (id, entry) in droppedPreparations {
            inFlightPreparations.removeValue(forKey: id)
            entry.task.cancel()
        }
        let droppedUploads = uploads.filter { $0.value.sessionID == sessionID || $0.value.peerID == peerID }
        for (id, upload) in droppedUploads {
            uploads.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: upload.fileURL)
        }
        exports = exports.filter { $0.value.sessionID != sessionID && $0.value.peerID != peerID }
        let droppedWorktrees = preparedWorktrees.filter {
            $0.value.sessionID == sessionID || $0.value.peerID == peerID
        }
        for (taskID, worktree) in droppedWorktrees {
            preparedWorktrees.removeValue(forKey: taskID)
            ownedWorktrees.removeValue(forKey: taskID)
            scheduleCleanup(of: worktree, revokeApproval: revokeApprovalHandler)
        }
    }

    func handlePeerRevoked(peerID: UUID) {
        let droppedPreparations = inFlightPreparations.filter { $0.value.peerID == peerID }
        for (id, entry) in droppedPreparations {
            inFlightPreparations.removeValue(forKey: id)
            entry.task.cancel()
        }
        let droppedUploads = uploads.filter { $0.value.peerID == peerID }
        for (id, upload) in droppedUploads {
            uploads.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: upload.fileURL)
        }
        exports = exports.filter { $0.value.peerID != peerID }
        let droppedWorktrees = preparedWorktrees.filter { $0.value.peerID == peerID }
        for (taskID, worktree) in droppedWorktrees {
            preparedWorktrees.removeValue(forKey: taskID)
            ownedWorktrees.removeValue(forKey: taskID)
            scheduleCleanup(of: worktree, revokeApproval: revokeApprovalHandler)
        }
    }

    func cancelAll() {
        for entry in inFlightPreparations.values { entry.task.cancel() }
        inFlightPreparations.removeAll()
        for upload in uploads.values { try? FileManager.default.removeItem(at: upload.fileURL) }
        uploads.removeAll()
        exports.removeAll()
        let droppedWorktrees = Array(preparedWorktrees.values)
        preparedWorktrees.removeAll()
        for worktree in droppedWorktrees {
            ownedWorktrees.removeValue(forKey: worktree.taskID)
            scheduleCleanup(of: worktree, revokeApproval: revokeApprovalHandler)
        }
    }

    func consumePreparedWorktree(
        for taskID: UUID, peer: PeerContext, expectedBaseCommit: String? = nil,
        auth: AuthorizationCheck? = nil
    ) -> PreparedWorktree? {
        pruneExpired()
        guard let worktree = preparedWorktrees[taskID],
            worktree.peerID == peer.peerID,
            worktree.peerFingerprint == peer.publicKeyFingerprint,
            worktree.sessionID == peer.sessionID
        else { return nil }
        if let expectedBaseCommit, worktree.baseCommit != expectedBaseCommit {
            preparedWorktrees.removeValue(forKey: taskID)
            ownedWorktrees.removeValue(forKey: taskID)
            scheduleCleanup(of: worktree, revokeApproval: auth?.revokeTemporaryApproval ?? revokeApprovalHandler)
            return nil
        }
        if let auth, !auth.isWorkspaceAllowed(worktree.repoPath) {
            preparedWorktrees.removeValue(forKey: taskID)
            ownedWorktrees.removeValue(forKey: taskID)
            scheduleCleanup(of: worktree, revokeApproval: auth.revokeTemporaryApproval)
            return nil
        }
        preparedWorktrees.removeValue(forKey: taskID)
        return worktree
    }

    func rollbackPreparedWorktree(
        _ worktree: PreparedWorktree,
        revokeApproval: (@MainActor @Sendable (String) -> Void)? = nil
    ) async {
        ownedWorktrees.removeValue(forKey: worktree.taskID)
        let revoke = revokeApproval ?? revokeApprovalHandler
        if worktree.addedTemporaryApproval {
            revoke?(worktree.path)
        }
        await AgentWorktreeManager.removeWorktree(
            at: worktree.path, repoRoot: worktree.repoPath, branch: worktree.branch)
    }

    func pruneExpired(now: ContinuousClock.Instant = .now) {
        let expiredUploads = uploads.filter { now - $0.value.createdAt > Self.transferTTL }
        for (id, upload) in expiredUploads {
            uploads.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: upload.fileURL)
        }
        exports = exports.filter { now - $0.value.createdAt <= Self.transferTTL }
        let expiredWorktrees = preparedWorktrees.filter { now - $0.value.createdAt > preparedWorktreeTTL }
        for (taskID, worktree) in expiredWorktrees {
            preparedWorktrees.removeValue(forKey: taskID)
            ownedWorktrees.removeValue(forKey: taskID)
            scheduleCleanup(of: worktree, revokeApproval: revokeApprovalHandler)
        }
    }

    private func scheduleCleanup(
        of worktree: PreparedWorktree,
        revokeApproval: (@MainActor @Sendable (String) -> Void)?
    ) {
        if worktree.addedTemporaryApproval {
            revokeApproval?(worktree.path)
        }
        let token = UUID()
        cleanupTasks.insert(token)
        Task { @MainActor [weak self] in
            await AgentWorktreeManager.removeWorktree(
                at: worktree.path, repoRoot: worktree.repoPath, branch: worktree.branch)
            self?.cleanupTasks.remove(token)
        }
    }

    // MARK: - Actions - Prepare & Import Base

    func prepareRepo(
        _ request: DelegatedRepoSyncRequest,
        from peer: PeerContext,
        candidateRepos: [String],
        worktreesRoot: URL,
        auth: AuthorizationCheck
    ) async -> DelegatedRepoSyncResponse {
        revokeApprovalHandler = auth.revokeTemporaryApproval
        pruneExpired()
        guard peer.effectiveScope >= .approve else {
            return .init(status: .refused, message: "Requires Run Agents & Tabs access.")
        }
        guard DelegatedGitWire.isValidCommitSHA(request.baseCommit) else {
            return .init(status: .refused, message: "Invalid base commit SHA.")
        }
        if let branch = request.branch, !DelegatedGitWire.hasSafeRefSyntax(branch) {
            return .init(status: .refused, message: "Invalid branch name.")
        }
        let prepToken = UUID()
        let task = Task { @MainActor [weak self] () -> DelegatedRepoSyncResponse in
            guard let self else { return .init(status: .refused, message: "Host is unavailable.") }
            return await self.performPrepareRepo(
                request, from: peer, candidateRepos: candidateRepos, worktreesRoot: worktreesRoot, auth: auth)
        }
        inFlightPreparations[prepToken] = InFlightPreparation(
            peerID: peer.peerID, peerFingerprint: peer.publicKeyFingerprint,
            sessionID: peer.sessionID, taskID: request.taskID, task: task)
        defer { inFlightPreparations.removeValue(forKey: prepToken) }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performPrepareRepo(
        _ request: DelegatedRepoSyncRequest,
        from peer: PeerContext,
        candidateRepos: [String],
        worktreesRoot: URL,
        auth: AuthorizationCheck
    ) async -> DelegatedRepoSyncResponse {
        guard !Task.isCancelled, await auth.isPeerActive(peer) else {
            return .init(status: .refused, message: "Session is no longer authorized.")
        }

        let repoPath: String
        if let explicit = request.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            let canonical = AgentWorktreeManager.canonicalPath(explicit)
            guard AskSessionStore.isFolder(canonical) else {
                return .init(status: .refused, message: "The requested folder isn’t authorized on this Mac.")
            }
            guard let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonical) else {
                return .init(status: .refused, message: "The requested folder isn’t a Git repository.")
            }
            guard AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonical) else {
                return .init(
                    status: .refused,
                    message:
                        "The requested folder is a subfolder of a Git repository; authorize the repository root instead."
                )
            }
            guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(topLevel) else {
                return .init(status: .refused, message: "The requested folder isn’t authorized on this Mac.")
            }
            if !request.identity.isEmpty {
                if let root = request.identity.rootCommitSHA, !DelegatedGitWire.isValidCommitSHA(root) {
                    return .init(status: .refused, message: "Invalid root commit SHA.")
                }
                let target = WorkspaceFolderFacts(
                    repositoryFingerprint: request.identity.repositoryFingerprint,
                    rootCommitSHA: request.identity.rootCommitSHA)
                let destinationIdentity = await WorkspaceFolderFacts.identity(of: topLevel)
                guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(topLevel) else {
                    return .init(status: .refused, message: "Session is no longer authorized.")
                }
                guard destinationIdentity.matchesRepository(target) else {
                    return .init(
                        status: .noMatch,
                        message: "The requested folder does not match the source repository.")
                }
            }
            repoPath = topLevel
        } else {
            guard !request.identity.isEmpty else {
                return .init(status: .refused, message: "Repository identity is required when no folder is named.")
            }
            if let root = request.identity.rootCommitSHA, !DelegatedGitWire.isValidCommitSHA(root) {
                return .init(status: .refused, message: "Invalid root commit SHA.")
            }
            let target = WorkspaceFolderFacts(
                repositoryFingerprint: request.identity.repositoryFingerprint,
                rootCommitSHA: request.identity.rootCommitSHA)
            let matches = await Self.matchingRepositories(
                for: target, among: candidateRepos, isWorkspaceAllowed: auth.isWorkspaceAllowed)
            guard !Task.isCancelled, await auth.isPeerActive(peer) else {
                return .init(status: .refused, message: "Session is no longer authorized.")
            }
            if matches.isEmpty {
                return .init(
                    status: .noMatch,
                    message: "No folder chats use on this Mac matches that repository.")
            }
            if matches.count > 1 {
                return .init(
                    status: .ambiguous,
                    message:
                        "Several folders on this Mac match that repository: \(matches.joined(separator: ", ")).")
            }
            guard auth.isWorkspaceAllowed(matches[0]) else {
                return .init(status: .refused, message: "The matched repository isn’t authorized on this Mac.")
            }
            repoPath = matches[0]
        }

        guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
            return .init(status: .refused, message: "Session is no longer authorized.")
        }

        if let transferID = request.transferID {
            guard let upload = uploads[transferID],
                upload.peerID == peer.peerID,
                upload.peerFingerprint == peer.publicKeyFingerprint,
                upload.sessionID == peer.sessionID,
                upload.taskID == request.taskID,
                upload.repoPath == repoPath,
                upload.baseCommit == request.baseCommit,
                upload.isComplete
            else {
                return .init(status: .refused, message: "Bundle upload is missing or incomplete.")
            }
            uploads.removeValue(forKey: transferID)
            defer { try? FileManager.default.removeItem(at: upload.fileURL) }
            do {
                let data = try Data(contentsOf: upload.fileURL)
                guard data.count <= DelegatedGitWire.maxBundleBytes else {
                    return .init(status: .refused, message: "Uploaded Git bundle exceeds the 32 MiB limit.")
                }
                guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
                    return .init(status: .refused, message: "Session is no longer authorized.")
                }
                let baseRef = DelegatedGitWire.baseRef(for: request.taskID)
                try await DelegatedGitTransfer.importBundle(
                    data, expectedHead: request.baseCommit, intoRef: baseRef, in: repoPath)
            } catch {
                return .init(status: .refused, message: error.localizedDescription)
            }
        } else {
            let hasLocal = await DelegatedGitTransfer.hasCommit(request.baseCommit, in: repoPath)
            guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
                return .init(status: .refused, message: "Session is no longer authorized.")
            }
            if !hasLocal {
                let fetched = await DelegatedGitTransfer.fetchCommitFromOrigin(request.baseCommit, in: repoPath)
                guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
                    return .init(status: .refused, message: "Session is no longer authorized.")
                }
                if !fetched {
                    pruneExpired()
                    guard uploads.count < Self.maxActiveUploads else {
                        return .init(status: .refused, message: "Too many concurrent Git transfers on this Mac.")
                    }
                    let transferID = UUID()
                    let fileURL = FileManager.default.temporaryDirectory
                        .appending(path: "ohm-delegated-upload-\(transferID.uuidString.lowercased()).bundle")
                    guard FileManager.default.createFile(atPath: fileURL.path, contents: Data()) else {
                        return .init(status: .refused, message: "Could not stage incoming Git bundle.")
                    }
                    uploads[transferID] = PendingUpload(
                        id: transferID, taskID: request.taskID, repoPath: repoPath,
                        baseCommit: request.baseCommit, peerID: peer.peerID,
                        peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID, fileURL: fileURL)
                    let known = await Self.recentKnownCommits(in: repoPath)
                    guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
                        uploads.removeValue(forKey: transferID)
                        try? FileManager.default.removeItem(at: fileURL)
                        return .init(status: .refused, message: "Session is no longer authorized.")
                    }
                    return .init(
                        status: .needsBundle, workspacePath: repoPath, baseCommit: request.baseCommit,
                        transferID: transferID, knownCommits: known)
                }
            }
        }

        guard request.createWorktree else {
            return .init(status: .ready, workspacePath: repoPath, baseCommit: request.baseCommit)
        }

        pruneExpired()
        if let existing = preparedWorktrees.removeValue(forKey: request.taskID) {
            ownedWorktrees.removeValue(forKey: request.taskID)
            scheduleCleanup(of: existing, revokeApproval: auth.revokeTemporaryApproval)
        }
        let peerPreparedCount = preparedWorktrees.values.count { $0.peerID == peer.peerID }
        guard peerPreparedCount < Self.maxPreparedWorktreesPerPeer else {
            return .init(status: .refused, message: "Too many prepared worktrees for this Mac.")
        }
        guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
            return .init(status: .refused, message: "Session is no longer authorized.")
        }

        let created: String
        do {
            let folderName = "task-\(request.taskID.uuidString.lowercased().prefix(12))"
            created = try await FolderMover(elsewhere: worktreesRoot).createWorktree(
                in: repoPath, baseCommit: request.baseCommit, branch: request.branch, name: folderName)
        } catch {
            return .init(status: .refused, message: error.localizedDescription)
        }

        let branchName = request.branch ?? "HEAD"
        guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
            await AgentWorktreeManager.removeWorktree(at: created, repoRoot: repoPath, branch: branchName)
            return .init(status: .refused, message: "Session is no longer authorized.")
        }
        guard let approved = await auth.approveTemporaryWorktree(created) else {
            await AgentWorktreeManager.removeWorktree(at: created, repoRoot: repoPath, branch: branchName)
            return .init(status: .refused, message: "Created worktree path failed authorization.")
        }
        guard !Task.isCancelled, await auth.isPeerActive(peer), auth.isWorkspaceAllowed(repoPath) else {
            if approved.addedApproval { auth.revokeTemporaryApproval(approved.canonical) }
            await AgentWorktreeManager.removeWorktree(at: created, repoRoot: repoPath, branch: branchName)
            return .init(status: .refused, message: "Session is no longer authorized.")
        }

        pruneExpired()
        if let replaced = preparedWorktrees.removeValue(forKey: request.taskID) {
            ownedWorktrees.removeValue(forKey: request.taskID)
            scheduleCleanup(of: replaced, revokeApproval: auth.revokeTemporaryApproval)
        }
        let prepared = PreparedWorktree(
            path: approved.canonical, branch: branchName, repoPath: repoPath,
            baseCommit: request.baseCommit, peerID: peer.peerID,
            peerFingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID,
            taskID: request.taskID, addedTemporaryApproval: approved.addedApproval,
            createdAt: .now)
        preparedWorktrees[request.taskID] = prepared
        ownedWorktrees[request.taskID] = OwnedWorktree(
            taskID: request.taskID, canonicalPath: approved.canonical, repoPath: repoPath,
            baseCommit: request.baseCommit, peerID: peer.peerID,
            peerFingerprint: peer.publicKeyFingerprint)
        return .init(
            status: .ready, workspacePath: approved.canonical, branch: request.branch,
            baseCommit: request.baseCommit)
    }

    func receiveUploadChunk(
        _ chunk: DelegatedBundleChunkRequest, from peer: PeerContext
    ) -> DelegatedBundleChunkAck? {
        pruneExpired()
        guard peer.effectiveScope >= .approve,
            var upload = uploads[chunk.transferID],
            upload.peerID == peer.peerID,
            upload.peerFingerprint == peer.publicKeyFingerprint,
            upload.sessionID == peer.sessionID,
            !upload.isComplete,
            chunk.offset == upload.receivedBytes,
            chunk.data.count <= DelegatedGitWire.maxChunkBytes,
            upload.receivedBytes + chunk.data.count <= DelegatedGitWire.maxBundleBytes
        else { return nil }
        do {
            let handle = try FileHandle(forWritingTo: upload.fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: chunk.data)
            upload.receivedBytes += chunk.data.count
            upload.isComplete = chunk.isLast
            uploads[chunk.transferID] = upload
            return DelegatedBundleChunkAck(receivedBytes: upload.receivedBytes)
        } catch {
            uploads.removeValue(forKey: chunk.transferID)
            try? FileManager.default.removeItem(at: upload.fileURL)
            return nil
        }
    }

    // MARK: - Actions - Export Result

    func exportResult(
        _ request: DelegatedResultExportRequest,
        from peer: PeerContext,
        auth: AuthorizationCheck
    ) async -> DelegatedResultExportResponse {
        pruneExpired()
        guard peer.effectiveScope >= .approve, await auth.isPeerActive(peer) else {
            return .init(status: .refused, message: "Requires Run Agents & Tabs access.")
        }
        guard DelegatedGitWire.isValidCommitSHA(request.baseCommit) else {
            return .init(status: .refused, message: "Invalid base commit SHA.")
        }
        let canonical = AgentWorktreeManager.canonicalPath(request.workspacePath)
        guard AskSessionStore.isFolder(canonical),
            let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonical),
            AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonical)
        else {
            return .init(status: .refused, message: "The requested worktree isn’t authorized on this Mac.")
        }
        guard !Task.isCancelled, await auth.isPeerActive(peer),
            auth.isTaskWorktreeAllowed(request.taskID, topLevel, peer)
        else {
            return .init(status: .refused, message: "The requested worktree isn’t authorized on this Mac.")
        }
        do {
            let headCommit = try await DelegatedGitTransfer.headCommit(in: topLevel)
            if headCommit == request.baseCommit {
                return .init(status: .noChanges, headCommit: headCommit, totalBytes: 0)
            }
            pruneExpired()
            guard exports.count + reservedExports < Self.maxActiveExports else {
                return .init(status: .refused, message: "Too many concurrent result exports on this Mac.")
            }
            reservedExports += 1
            defer { reservedExports -= 1 }
            let bundle = try await DelegatedGitTransfer.exportIncrementalBundle(
                head: headCommit, excluding: [request.baseCommit], in: topLevel,
                maxBytes: DelegatedGitWire.maxBundleBytes)
            guard !Task.isCancelled, await auth.isPeerActive(peer),
                auth.isTaskWorktreeAllowed(request.taskID, topLevel, peer)
            else {
                return .init(status: .refused, message: "The requested worktree isn’t authorized on this Mac.")
            }
            if bundle.isEmpty {
                return .init(status: .noChanges, headCommit: headCommit, totalBytes: 0)
            }
            let diffStat = await DelegatedGitTransfer.diffStat(
                base: request.baseCommit, head: headCommit, in: topLevel)
            guard !Task.isCancelled, await auth.isPeerActive(peer),
                auth.isTaskWorktreeAllowed(request.taskID, topLevel, peer)
            else {
                return .init(status: .refused, message: "The requested worktree isn’t authorized on this Mac.")
            }
            let transferID = UUID()
            exports[transferID] = PendingExport(
                id: transferID, taskID: request.taskID, workspacePath: topLevel,
                peerID: peer.peerID, peerFingerprint: peer.publicKeyFingerprint,
                sessionID: peer.sessionID, data: bundle)
            return .init(
                status: .exported, transferID: transferID, headCommit: headCommit,
                totalBytes: bundle.count, diffStat: diffStat)
        } catch {
            return .init(status: .refused, message: error.localizedDescription)
        }
    }

    func fetchResultChunk(
        _ request: DelegatedResultChunkRequest, from peer: PeerContext,
        auth: AuthorizationCheck? = nil
    ) -> DelegatedResultChunkResponse? {
        pruneExpired()
        guard peer.effectiveScope >= .approve,
            let export = exports[request.transferID],
            export.peerID == peer.peerID,
            export.peerFingerprint == peer.publicKeyFingerprint,
            export.sessionID == peer.sessionID,
            request.offset >= 0,
            request.offset <= export.data.count,
            request.maxBytes > 0,
            request.maxBytes <= DelegatedGitWire.maxChunkBytes
        else { return nil }
        if let auth, !auth.isTaskWorktreeAllowed(export.taskID, export.workspacePath, peer) {
            exports.removeValue(forKey: request.transferID)
            return nil
        }
        let end = min(request.offset + request.maxBytes, export.data.count)
        let slice = export.data.subdata(in: request.offset..<end)
        let eof = end >= export.data.count
        if eof { exports.removeValue(forKey: request.transferID) }
        return DelegatedResultChunkResponse(offset: request.offset, data: slice, eof: eof)
    }

    // MARK: - Actions - Repository Matching

    private static func matchingRepositories(
        for target: WorkspaceFolderFacts,
        among candidates: [String],
        isWorkspaceAllowed: @MainActor @Sendable (String) -> Bool
    ) async -> [String] {
        var seen = Set<String>()
        var matches: [String] = []
        for raw in candidates {
            guard !isManagedWorktreePath(raw) else { continue }
            let canonical = AgentWorktreeManager.canonicalPath(raw)
            guard AskSessionStore.isFolder(canonical),
                let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonical),
                AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonical),
                isWorkspaceAllowed(topLevel),
                seen.insert(topLevel).inserted
            else { continue }
            let identity = await WorkspaceFolderFacts.identity(of: topLevel)
            if identity.matchesRepository(target) {
                matches.append(topLevel)
            }
        }
        return matches
    }

    /// Reads up to `DelegatedGitWire.maxKnownCommits` valid commit SHAs already present in `repoPath`
    /// so the coordinator can produce a small incremental bundle.
    private static func recentKnownCommits(in repoPath: String) async -> [String] {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/git")
            process.arguments = [
                "-C", repoPath,
                "-c", "core.hooksPath=/dev/null",
                "-c", "core.fsmonitor=false",
                "rev-list", "--max-count=\(DelegatedGitWire.maxKnownCommits)", "--all",
            ]
            var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            env["GIT_TERMINAL_PROMPT"] = "0"
            env["GIT_ASKPASS"] = ""
            env["SSH_ASKPASS"] = ""
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return [] }
                return String(decoding: data, as: UTF8.self)
                    .split(whereSeparator: \.isNewline)
                    .map(String.init)
                    .filter(DelegatedGitWire.isValidCommitSHA)
            } catch {
                return []
            }
        }.value
    }
}

// MARK: - OhmMacDeviceLinkHost Integration

extension OhmMacDeviceLinkHost {
    func delegatedAuthorizationCheck() -> DelegatedRepoHost.AuthorizationCheck {
        .init(
            isPeerActive: { [weak self] peer in
                guard let self else { return false }
                return await self.isDelegatedPeerAuthorized(peer)
            },
            isWorkspaceAllowed: { [weak self] canonicalTopLevel in
                guard let self else { return false }
                return self.isApprovedAndShareableWorkspace(canonicalTopLevel)
            },
            isTaskWorktreeAllowed: { [weak self] taskID, canonicalWorktree, peer in
                guard let self else { return false }
                return self.isDelegatedTaskWorktreeAuthorized(
                    taskID: taskID, canonicalWorktree: canonicalWorktree, peer: peer)
            },
            approveTemporaryWorktree: { path in
                await OhmWorkspaceService().approveTemporaryFolder(path)
            },
            revokeTemporaryApproval: { canonical in
                UserDefaultsWorkspaceApprovalStore().remove(AgentWorktreeManager.canonicalPath(canonical))
            })
    }

    func prepareDelegatedRepo(
        _ request: DelegatedRepoSyncRequest, from peer: PeerContext
    ) async -> DelegatedRepoSyncResponse {
        await delegation.prepareRepo(
            request,
            from: peer,
            candidateRepos: delegatedCandidateRepos(),
            worktreesRoot: AgentWorktreeManager.defaultRoot,
            auth: delegatedAuthorizationCheck())
    }

    func receiveDelegatedBundleChunk(
        _ chunk: DelegatedBundleChunkRequest, from peer: PeerContext
    ) async -> DelegatedBundleChunkAck? {
        guard await isDelegatedPeerAuthorized(peer) else { return nil }
        return delegation.receiveUploadChunk(chunk, from: peer)
    }

    func exportDelegatedResult(
        _ request: DelegatedResultExportRequest, from peer: PeerContext
    ) async -> DelegatedResultExportResponse {
        await delegation.exportResult(request, from: peer, auth: delegatedAuthorizationCheck())
    }

    func fetchDelegatedResultChunk(
        _ request: DelegatedResultChunkRequest, from peer: PeerContext
    ) async -> DelegatedResultChunkResponse? {
        guard await isDelegatedPeerAuthorized(peer) else { return nil }
        return delegation.fetchResultChunk(request, from: peer, auth: delegatedAuthorizationCheck())
    }

    func isDelegatedPeerAuthorized(_ peer: PeerContext) async -> Bool {
        guard peer.effectiveScope >= .approve,
            let device = bridge.device(fingerprint: peer.publicKeyFingerprint),
            device.id == peer.peerID,
            device.grantedScope >= .approve,
            await server?.isSessionCurrent(fingerprint: peer.publicKeyFingerprint, sessionID: peer.sessionID) == true
        else { return false }
        return true
    }

    func isApprovedAndShareableWorkspace(_ canonicalPath: String) -> Bool {
        guard ask() != nil else { return false }
        let approvedRoots = UserDefaultsWorkspaceApprovalStore().approvedPaths().map(
            AgentWorktreeManager.canonicalPath)
        guard approvedRoots.contains(where: { AgentWorktreeManager.isInsideOrEqual(canonicalPath, root: $0) }) else {
            return false
        }
        return !hasLockedOrPrivateThread(touching: canonicalPath)
    }

    private func hasLockedOrPrivateThread(touching canonicalPath: String) -> Bool {
        guard let store = ask() else { return true }
        for thread in store.threads where thread.hostDeviceID == nil {
            guard store.touchesPrivateSpace(thread) || !isShareableThread(thread) else { continue }
            let paths = [thread.workspacePath, thread.delegatedWorktreePath].compactMap { $0 }
            for raw in paths {
                let candidate = AgentWorktreeManager.canonicalPath(raw)
                if AgentWorktreeManager.isInsideOrEqual(candidate, root: canonicalPath)
                    || AgentWorktreeManager.isInsideOrEqual(canonicalPath, root: candidate)
                {
                    return true
                }
            }
        }
        return false
    }

    private func isDelegatedTaskWorktreeAuthorized(
        taskID: UUID, canonicalWorktree: String, peer: PeerContext
    ) -> Bool {
        guard let store = ask() else { return false }
        let approvedRoots = UserDefaultsWorkspaceApprovalStore().approvedPaths().map(
            AgentWorktreeManager.canonicalPath)
        let worktreeApproved = approvedRoots.contains {
            AgentWorktreeManager.isInsideOrEqual(canonicalWorktree, root: $0)
        }
        guard worktreeApproved, !hasLockedOrPrivateThread(touching: canonicalWorktree) else { return false }

        if let owned = delegation.ownedWorktree(for: taskID) {
            guard owned.peerID == peer.peerID,
                owned.peerFingerprint == peer.publicKeyFingerprint,
                owned.canonicalPath == canonicalWorktree,
                isApprovedAndShareableWorkspace(owned.repoPath)
            else { return false }
            if let hosted = store.threads.first(where: { $0.hostDeviceID == nil && $0.delegatedTaskID == taskID }) {
                return !store.touchesPrivateSpace(hosted) && isShareableThread(hosted)
            }
            return true
        }

        // Cross-restart fallback: only export from a live, shareable delegated thread owned by this peer and task.
        return store.threads.contains { thread in
            thread.hostDeviceID == nil
                && thread.delegatedTaskID == taskID
                && thread.delegatedFrom?.deviceID == peer.peerID
                && !store.touchesPrivateSpace(thread)
                && isShareableThread(thread)
                && thread.delegatedWorktreePath.map(AgentWorktreeManager.canonicalPath) == canonicalWorktree
        }
    }

    private func delegatedCandidateRepos() -> [String] {
        guard let store = ask() else { return [] }
        var paths = Set<String>()
        for thread in store.threads
        where thread.hostDeviceID == nil && !store.touchesPrivateSpace(thread) && isShareableThread(thread) {
            guard thread.delegatedWorktreePath == nil, let path = thread.workspacePath,
                !DelegatedRepoHost.isManagedWorktreePath(path)
            else { continue }
            let canonical = AgentWorktreeManager.canonicalPath(path)
            if isApprovedAndShareableWorkspace(canonical) {
                paths.insert(canonical)
            }
        }
        return paths.sorted()
    }
}
