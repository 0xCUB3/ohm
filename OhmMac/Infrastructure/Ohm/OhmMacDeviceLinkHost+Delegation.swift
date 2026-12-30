import Foundation
import OhmAgentRuntime
import OhmCore
import OhmDeviceLink

/// Host-side state and Git bundle transfer orchestration for exact-commit multi-Mac delegation.
@MainActor
final class DelegatedRepoHost {
    // MARK: - Types

    /// Why a device doesn't get what it asked for, in words it can show.
    private struct Refusal: LocalizedError {
        let errorDescription: String?

        init(_ reason: String) { errorDescription = reason }
    }

    struct AuthorizationCheck: Sendable {
        let isPeerActive: @MainActor @Sendable (_ peer: PeerContext) async -> Bool
        let isWorkspaceAllowed: @MainActor @Sendable (_ canonicalTopLevel: String) -> Bool
        let isTaskWorktreeAllowed:
            @MainActor @Sendable (_ taskID: UUID, _ canonicalWorktree: String, _ peer: PeerContext) -> Bool
        let approveTemporaryWorktree:
            @MainActor @Sendable (_ path: String) async -> (canonical: String, addedApproval: Bool)?
        let revokeTemporaryApproval: @MainActor @Sendable (_ canonical: String) -> Void

        /// Throws `reason` unless `peer` may still have what `allows` looks at. Access can end while anything is waited
        /// for, so this is asked again after each wait.
        @MainActor
        fileprivate func recheck(
            _ peer: PeerContext, or reason: String = "Session is no longer authorized.",
            allows: @MainActor () -> Bool = { true }
        ) async throws {
            guard await isPeerActive(peer), !Task.isCancelled, allows() else { throw Refusal(reason) }
        }
    }

    /// A worktree made for one delegated task, from its preparation until its chat takes it over.
    struct Worktree: Sendable {
        /// The preparation that made it, as a task that is asked for again gets another.
        fileprivate let preparationID: UUID
        let taskID: UUID
        let peer: PeerContext
        let repoPath: String
        let baseCommit: String
        let branch: String
        fileprivate(set) var path: String
        /// Takes back the approval the worktree's folder got for the task. Nil when it had one already.
        fileprivate var revokeApproval: (@MainActor @Sendable (String) -> Void)?
        fileprivate var expiresAt = ContinuousClock.now

        fileprivate func remove() async {
            await AgentWorktreeManager.removeWorktree(at: path, repoRoot: repoPath, branch: branch)
        }
    }

    private struct PendingUpload {
        let taskID: UUID
        let peer: PeerContext
        let repoPath: String
        let baseCommit: String
        let fileURL: URL
        var receivedBytes = 0
        var isComplete = false
        let expiresAt = ContinuousClock.now + transferTTL
    }

    private struct PendingExport {
        let taskID: UUID
        let peer: PeerContext
        let workspacePath: String
        let data: Data
        let expiresAt = ContinuousClock.now + transferTTL
    }

    private struct InFlightPreparation {
        let peer: PeerContext
        let task: Task<DelegatedRepoSyncResponse, Never>
    }

    // MARK: - Static Variables

    static let maxActiveUploads = 8
    static let maxActiveExports = 8
    static let maxPreparedWorktreesPerPeer = 8
    nonisolated static let transferTTL: Duration = .seconds(600)
    static let preparedWorktreeTTL: Duration = .seconds(300)

    // MARK: - Variables

    private let preparedWorktreeTTL: Duration
    private var uploads: [UUID: PendingUpload] = [:]
    private var exports: [UUID: PendingExport] = [:]
    private var reservedExports = 0
    /// By device, the worktrees being made, which count toward its limit.
    private var reservedWorktrees: [UUID: Int] = [:]
    /// By task, its newest preparation while that is under way. An earlier one that finds another here, or none, neither
    /// replaces nor removes what the newest made.
    private(set) var latestPreparations: [UUID: UUID] = [:]
    /// By task, the worktrees no chat has taken over yet.
    private var preparedWorktrees: [UUID: Worktree] = [:]
    /// By task, every worktree made here, which only the device it was made for may have results from.
    private var ownedWorktrees: [UUID: Worktree] = [:]
    private var inFlightPreparations: [UUID: InFlightPreparation] = [:]
    private var cachedRootCommits: [String: String] = [:]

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

    func ownedWorktree(for taskID: UUID) -> Worktree? { ownedWorktrees[taskID] }

    func cacheRootCommitSHA(for paths: [String]) async {
        for path in paths where cachedRootCommits[path] == nil {
            if let root = await WorkspaceFolderFacts.identity(of: path).rootCommitSHA {
                cachedRootCommits[path] = root
            }
        }
    }

    // MARK: - Actions - Lifecycle

    /// Drops what one session began. A device that reconnected has another by now, whose transfers go on.
    func handleSessionEnded(_ sessionID: UUID) { discard { peer, _ in peer.sessionID == sessionID } }

    func handlePeerRevoked(peerID: UUID) { discard { peer, _ in peer.peerID == peerID } }

    func cancelAll() { discard { _, _ in true } }

    private func pruneExpired() {
        let now = ContinuousClock.now
        discard { _, expiresAt in expiresAt.map { now > $0 } ?? false }
    }

    /// Ends each preparation and transfer, and removes each worktree no chat took over, that `isOver` says is over.
    private func discard(where isOver: (_ peer: PeerContext, _ expiresAt: ContinuousClock.Instant?) -> Bool) {
        for (id, preparation) in inFlightPreparations where isOver(preparation.peer, nil) {
            inFlightPreparations.removeValue(forKey: id)
            preparation.task.cancel()
        }
        for (id, upload) in uploads where isOver(upload.peer, upload.expiresAt) { discardUpload(id) }
        for (id, export) in exports where isOver(export.peer, export.expiresAt) { exports.removeValue(forKey: id) }
        for (taskID, worktree) in preparedWorktrees where isOver(worktree.peer, worktree.expiresAt) {
            discardPreparedWorktree(for: taskID)
        }
    }

    private func discardUpload(_ id: UUID) {
        guard let upload = uploads.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: upload.fileURL)
    }

    private func discardPreparedWorktree(for taskID: UUID) {
        guard let worktree = preparedWorktrees.removeValue(forKey: taskID) else { return }
        disown(worktree)
        Task { await worktree.remove() }
    }

    private func disown(_ worktree: Worktree) {
        if ownedWorktrees[worktree.taskID]?.preparationID == worktree.preparationID {
            ownedWorktrees.removeValue(forKey: worktree.taskID)
        }
        worktree.revokeApproval?(worktree.path)
    }

    func consumePreparedWorktree(
        for taskID: UUID, peer: PeerContext, expectedBaseCommit: String? = nil,
        auth: AuthorizationCheck? = nil
    ) -> Worktree? {
        pruneExpired()
        guard let worktree = preparedWorktrees[taskID], worktree.peer.isSameSession(as: peer) else { return nil }
        guard expectedBaseCommit == nil || worktree.baseCommit == expectedBaseCommit,
            auth?.isWorkspaceAllowed(worktree.repoPath) != false
        else {
            discardPreparedWorktree(for: taskID)
            return nil
        }
        preparedWorktrees.removeValue(forKey: taskID)
        return worktree
    }

    /// Removes a worktree whose chat didn't start after all.
    func rollbackPreparedWorktree(_ worktree: Worktree) async {
        disown(worktree)
        await worktree.remove()
    }

    // MARK: - Actions - Prepare & Import Base

    func prepareRepo(
        _ request: DelegatedRepoSyncRequest,
        from peer: PeerContext,
        candidateRepos: [String],
        worktreesRoot: URL,
        auth: AuthorizationCheck
    ) async -> DelegatedRepoSyncResponse {
        pruneExpired()
        guard peer.effectiveScope >= .approve else {
            return .init(status: .refused, message: "Requires Run Agents & Tabs access.")
        }
        guard GitName.isCommitSHA(request.baseCommit) else {
            return .init(status: .refused, message: "Invalid base commit SHA.")
        }
        if let branch = request.branch, !GitName.isSafeRef(branch) {
            return .init(status: .refused, message: "Invalid branch name.")
        }
        let preparationID = UUID()
        latestPreparations[request.taskID] = preparationID
        let task = Task { @MainActor [weak self] () -> DelegatedRepoSyncResponse in
            do {
                guard let self else { throw Refusal("Host is unavailable.") }
                return try await self.performPrepareRepo(
                    request, id: preparationID, from: peer, candidateRepos: candidateRepos,
                    worktreesRoot: worktreesRoot, auth: auth)
            } catch {
                return .init(status: .refused, message: error.localizedDescription)
            }
        }
        inFlightPreparations[preparationID] = InFlightPreparation(peer: peer, task: task)
        defer {
            inFlightPreparations.removeValue(forKey: preparationID)
            if latestPreparations[request.taskID] == preparationID {
                latestPreparations.removeValue(forKey: request.taskID)
            }
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performPrepareRepo(
        _ request: DelegatedRepoSyncRequest,
        id preparationID: UUID,
        from peer: PeerContext,
        candidateRepos: [String],
        worktreesRoot: URL,
        auth: AuthorizationCheck
    ) async throws -> DelegatedRepoSyncResponse {
        try await auth.recheck(peer)
        if !request.identity.isEmpty, let root = request.identity.rootCommitSHA, !GitName.isCommitSHA(root) {
            throw Refusal("Invalid root commit SHA.")
        }
        let target = WorkspaceFolderFacts(
            repositoryFingerprint: request.identity.repositoryFingerprint,
            rootCommitSHA: request.identity.rootCommitSHA)

        let repoPath: String
        if let explicit = request.workspacePath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            let unauthorized = "The requested folder isn’t authorized on this Mac."
            let canonical = AgentWorktreeManager.canonicalPath(explicit)
            guard AskSessionStore.isFolder(canonical) else { throw Refusal(unauthorized) }
            guard let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonical) else {
                throw Refusal("The requested folder isn’t a Git repository.")
            }
            guard AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonical) else {
                throw Refusal(
                    "The requested folder is a subfolder of a Git repository; authorize the repository root instead.")
            }
            try await auth.recheck(peer, or: unauthorized) { auth.isWorkspaceAllowed(topLevel) }
            if !request.identity.isEmpty {
                let destinationIdentity = await WorkspaceFolderFacts.identity(of: topLevel)
                try await auth.recheck(peer) { auth.isWorkspaceAllowed(topLevel) }
                guard destinationIdentity.matchesRepository(target) else {
                    return .init(
                        status: .noMatch,
                        message: "The requested folder does not match the source repository.")
                }
            }
            repoPath = topLevel
        } else {
            guard !request.identity.isEmpty else {
                throw Refusal("Repository identity is required when no folder is named.")
            }
            let matches = await Self.matchingRepositories(
                for: target, among: candidateRepos, isWorkspaceAllowed: auth.isWorkspaceAllowed)
            try await auth.recheck(peer)
            guard let match = matches.first else {
                return .init(
                    status: .noMatch,
                    message: "No folder chats use on this Mac matches that repository.")
            }
            guard matches.count == 1 else {
                return .init(
                    status: .ambiguous,
                    message:
                        "Several folders on this Mac match that repository: \(matches.joined(separator: ", ")).")
            }
            repoPath = match
        }

        func recheck() async throws {
            try await auth.recheck(peer) { auth.isWorkspaceAllowed(repoPath) }
            guard latestPreparations[request.taskID] == preparationID else {
                throw Refusal("A newer request for this task took its place.")
            }
        }
        try await recheck()

        if let transferID = request.transferID {
            guard let upload = uploads[transferID],
                upload.peer.isSameSession(as: peer),
                upload.taskID == request.taskID,
                upload.repoPath == repoPath,
                upload.baseCommit == request.baseCommit,
                upload.isComplete
            else { throw Refusal("Bundle upload is missing or incomplete.") }
            uploads.removeValue(forKey: transferID)
            defer { try? FileManager.default.removeItem(at: upload.fileURL) }
            let data = try Data(contentsOf: upload.fileURL)
            guard data.count <= DelegatedGitWire.maxBundleBytes else {
                throw Refusal("Uploaded Git bundle exceeds the 32 MiB limit.")
            }
            try await recheck()
            try await DelegatedGitTransfer.importBundle(
                data, expectedHead: request.baseCommit, intoRef: DelegatedGitWire.baseRef(for: request.taskID),
                in: repoPath)
        } else {
            var hasBase = await DelegatedGitTransfer.hasCommit(request.baseCommit, in: repoPath)
            try await recheck()
            if !hasBase {
                hasBase = await DelegatedGitTransfer.fetchCommitFromOrigin(request.baseCommit, in: repoPath)
                try await recheck()
            }
            if !hasBase {
                let known = await DelegatedGitTransfer.recentCommits(DelegatedGitWire.maxKnownCommits, in: repoPath)
                try await recheck()
                return .init(
                    status: .needsBundle, workspacePath: repoPath, baseCommit: request.baseCommit,
                    transferID: try beginUpload(for: request, into: repoPath, from: peer), knownCommits: known)
            }
        }

        guard request.createWorktree else {
            return .init(status: .ready, workspacePath: repoPath, baseCommit: request.baseCommit)
        }

        try await recheck()
        pruneExpired()
        discardPreparedWorktree(for: request.taskID)
        let held =
            preparedWorktrees.values.count { $0.peer.peerID == peer.peerID }
            + reservedWorktrees[peer.peerID, default: 0]
        guard held < Self.maxPreparedWorktreesPerPeer else {
            throw Refusal("Too many prepared worktrees for this Mac.")
        }
        reservedWorktrees[peer.peerID, default: 0] += 1
        defer { reservedWorktrees[peer.peerID, default: 0] -= 1 }

        // A folder of its own, since the one of an earlier preparation may still be going away.
        let folderName =
            "task-\(request.taskID.uuidString.lowercased().prefix(12))-\(preparationID.uuidString.lowercased().prefix(8))"
        let created = try await FolderMover(elsewhere: worktreesRoot).createWorktree(
            in: repoPath, baseCommit: request.baseCommit, branch: request.branch, name: folderName)
        var worktree = Worktree(
            preparationID: preparationID, taskID: request.taskID, peer: peer, repoPath: repoPath,
            baseCommit: request.baseCommit,
            branch: request.branch ?? "HEAD", path: created)
        do {
            try await recheck()
            guard let approved = await auth.approveTemporaryWorktree(created) else {
                throw Refusal("Created worktree path failed authorization.")
            }
            worktree.path = approved.canonical
            worktree.revokeApproval = approved.addedApproval ? auth.revokeTemporaryApproval : nil
            try await recheck()
        } catch {
            worktree.revokeApproval?(worktree.path)
            await worktree.remove()
            throw error
        }

        pruneExpired()
        discardPreparedWorktree(for: request.taskID)
        worktree.expiresAt = .now + preparedWorktreeTTL
        preparedWorktrees[request.taskID] = worktree
        ownedWorktrees[request.taskID] = worktree
        return .init(
            status: .ready, workspacePath: worktree.path, branch: request.branch,
            baseCommit: request.baseCommit)
    }

    /// Makes room for the bundle that brings the base commit of `request`.
    private func beginUpload(
        for request: DelegatedRepoSyncRequest, into repoPath: String, from peer: PeerContext
    ) throws -> UUID {
        pruneExpired()
        guard uploads.count < Self.maxActiveUploads else {
            throw Refusal("Too many concurrent Git transfers on this Mac.")
        }
        let transferID = UUID()
        let fileURL = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegated-upload-\(transferID.uuidString.lowercased()).bundle")
        guard FileManager.default.createFile(atPath: fileURL.path, contents: Data()) else {
            throw Refusal("Could not stage incoming Git bundle.")
        }
        uploads[transferID] = PendingUpload(
            taskID: request.taskID, peer: peer, repoPath: repoPath, baseCommit: request.baseCommit, fileURL: fileURL)
        return transferID
    }

    func receiveUploadChunk(
        _ chunk: DelegatedBundleChunkRequest, from peer: PeerContext
    ) -> DelegatedBundleChunkAck? {
        pruneExpired()
        guard peer.effectiveScope >= .approve,
            var upload = uploads[chunk.transferID],
            upload.peer.isSameSession(as: peer),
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
            discardUpload(chunk.transferID)
            return nil
        }
    }

    // MARK: - Actions - Export Result

    func exportResult(
        _ request: DelegatedResultExportRequest,
        from peer: PeerContext,
        auth: AuthorizationCheck
    ) async -> DelegatedResultExportResponse {
        do {
            return try await performExportResult(request, from: peer, auth: auth)
        } catch {
            return .init(status: .refused, message: error.localizedDescription)
        }
    }

    private func performExportResult(
        _ request: DelegatedResultExportRequest,
        from peer: PeerContext,
        auth: AuthorizationCheck
    ) async throws -> DelegatedResultExportResponse {
        pruneExpired()
        try await auth.recheck(peer, or: "Requires Run Agents & Tabs access.") { peer.effectiveScope >= .approve }
        guard GitName.isCommitSHA(request.baseCommit) else { throw Refusal("Invalid base commit SHA.") }
        let unauthorized = "The requested worktree isn’t authorized on this Mac."
        let canonical = AgentWorktreeManager.canonicalPath(request.workspacePath)
        guard AskSessionStore.isFolder(canonical),
            let topLevel = await DelegatedGitTransfer.gitTopLevel(of: canonical),
            AgentWorktreeManager.isInsideOrEqual(topLevel, root: canonical)
        else { throw Refusal(unauthorized) }
        func recheck() async throws {
            try await auth.recheck(peer, or: unauthorized) {
                auth.isTaskWorktreeAllowed(request.taskID, topLevel, peer)
            }
        }
        try await recheck()
        let headCommit = try await DelegatedGitTransfer.headCommit(in: topLevel)
        if headCommit == request.baseCommit {
            return .init(status: .noChanges, headCommit: headCommit, totalBytes: 0)
        }
        pruneExpired()
        guard exports.count + reservedExports < Self.maxActiveExports else {
            throw Refusal("Too many concurrent result exports on this Mac.")
        }
        reservedExports += 1
        defer { reservedExports -= 1 }
        let bundle = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: headCommit, excluding: [request.baseCommit], in: topLevel,
            maxBytes: DelegatedGitWire.maxBundleBytes)
        try await recheck()
        if bundle.isEmpty {
            return .init(status: .noChanges, headCommit: headCommit, totalBytes: 0)
        }
        let diffStat = await DelegatedGitTransfer.diffStat(base: request.baseCommit, head: headCommit, in: topLevel)
        try await recheck()
        let transferID = UUID()
        exports[transferID] = PendingExport(
            taskID: request.taskID, peer: peer, workspacePath: topLevel, data: bundle)
        return .init(
            status: .exported, transferID: transferID, headCommit: headCommit,
            totalBytes: bundle.count, diffStat: diffStat)
    }

    func fetchResultChunk(
        _ request: DelegatedResultChunkRequest, from peer: PeerContext,
        auth: AuthorizationCheck
    ) -> DelegatedResultChunkResponse? {
        pruneExpired()
        guard peer.effectiveScope >= .approve,
            let export = exports[request.transferID],
            export.peer.isSameSession(as: peer),
            request.offset >= 0,
            request.offset <= export.data.count,
            request.maxBytes > 0,
            request.maxBytes <= DelegatedGitWire.maxChunkBytes
        else { return nil }
        guard auth.isTaskWorktreeAllowed(export.taskID, export.workspacePath, peer) else {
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

    private func isDelegatedPeerAuthorized(_ peer: PeerContext) async -> Bool {
        guard peer.effectiveScope >= .approve else { return false }
        return await isPeerSessionCurrent(peer)
    }

    func isApprovedAndShareableWorkspace(_ canonicalPath: String) -> Bool {
        let isApproved = UserDefaultsWorkspaceApprovalStore().approvedPaths().contains {
            AgentWorktreeManager.isInsideOrEqual(canonicalPath, root: AgentWorktreeManager.canonicalPath($0))
        }
        return ask() != nil && isApproved && !hasLockedOrPrivateThread(touching: canonicalPath)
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
        guard let store = ask(), isApprovedAndShareableWorkspace(canonicalWorktree) else { return false }

        if let owned = delegation.ownedWorktree(for: taskID) {
            guard owned.peer.isSameDevice(as: peer), owned.path == canonicalWorktree,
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
