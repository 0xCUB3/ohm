import Foundation
import OhmAgentRuntime
import OhmDeviceLink
import OhmDeviceLinkHost
import Testing

@Suite("Multi-Mac delegated Git exchange")
struct DelegationExchangeTests {
    // MARK: - Helpers

    private actor FakeHostState {
        var uploads:
            [UUID: (taskID: UUID, baseCommit: String, repoPath: String, peerID: UUID, data: Data, complete: Bool)] =
                [:]
        var exports: [UUID: (peerID: UUID, data: Data)] = [:]
        let repoB: String
        let worktreesRoot: URL

        init(repoB: String, worktreesRoot: URL) {
            self.repoB = repoB
            self.worktreesRoot = worktreesRoot
        }

        func prepare(_ request: DelegatedRepoSyncRequest, peer: PeerContext) async -> DelegatedRepoSyncResponse {
            guard DelegatedGitWire.isValidCommitSHA(request.baseCommit) else {
                return .init(status: .refused, message: "Invalid base commit SHA.")
            }
            if let transferID = request.transferID {
                guard let upload = uploads.removeValue(forKey: transferID),
                    upload.peerID == peer.peerID,
                    upload.taskID == request.taskID,
                    upload.baseCommit == request.baseCommit,
                    upload.complete
                else {
                    return .init(status: .refused, message: "Upload missing or incomplete.")
                }
                do {
                    try await DelegatedGitTransfer.importBundle(
                        upload.data, expectedHead: request.baseCommit,
                        intoRef: DelegatedGitWire.baseRef(for: request.taskID), in: upload.repoPath)
                } catch {
                    return .init(status: .refused, message: error.localizedDescription)
                }
            } else if !(await DelegatedGitTransfer.hasCommit(request.baseCommit, in: repoB)) {
                let transferID = UUID()
                let known = (try? await DelegatedGitTransfer.headCommit(in: repoB)).map { [$0] } ?? []
                uploads[transferID] = (request.taskID, request.baseCommit, repoB, peer.peerID, Data(), false)
                return .init(
                    status: .needsBundle, workspacePath: repoB, baseCommit: request.baseCommit,
                    transferID: transferID, knownCommits: known)
            }
            guard request.createWorktree else {
                return .init(status: .ready, workspacePath: repoB, baseCommit: request.baseCommit)
            }
            do {
                let wt = try await FolderMover(elsewhere: worktreesRoot).createWorktree(
                    in: repoB, baseCommit: request.baseCommit, branch: request.branch,
                    name: "wt-\(request.taskID.uuidString.lowercased().prefix(8))")
                return .init(status: .ready, workspacePath: wt, branch: request.branch, baseCommit: request.baseCommit)
            } catch {
                return .init(status: .refused, message: error.localizedDescription)
            }
        }

        func uploadChunk(_ chunk: DelegatedBundleChunkRequest, peer: PeerContext) -> DelegatedBundleChunkAck? {
            guard var upload = uploads[chunk.transferID],
                upload.peerID == peer.peerID,
                !upload.complete,
                chunk.offset == upload.data.count
            else { return nil }
            upload.data.append(chunk.data)
            upload.complete = chunk.isLast
            uploads[chunk.transferID] = upload
            return DelegatedBundleChunkAck(receivedBytes: upload.data.count)
        }

        func exportResult(
            _ request: DelegatedResultExportRequest, peer: PeerContext
        ) async -> DelegatedResultExportResponse {
            guard DelegatedGitWire.isValidCommitSHA(request.baseCommit) else {
                return .init(status: .refused, message: "Invalid base commit SHA.")
            }
            do {
                let head = try await DelegatedGitTransfer.headCommit(in: request.workspacePath)
                if head == request.baseCommit {
                    return .init(status: .noChanges, headCommit: head, totalBytes: 0)
                }
                let bundle = try await DelegatedGitTransfer.exportIncrementalBundle(
                    head: head, excluding: [request.baseCommit], in: request.workspacePath,
                    maxBytes: DelegatedGitWire.maxBundleBytes)
                if bundle.isEmpty {
                    return .init(status: .noChanges, headCommit: head, totalBytes: 0)
                }
                let stat = await DelegatedGitTransfer.diffStat(
                    base: request.baseCommit, head: head, in: request.workspacePath)
                let transferID = UUID()
                exports[transferID] = (peer.peerID, bundle)
                return .init(
                    status: .exported, transferID: transferID, headCommit: head,
                    totalBytes: bundle.count, diffStat: stat)
            } catch {
                return .init(status: .refused, message: error.localizedDescription)
            }
        }

        func fetchChunk(_ request: DelegatedResultChunkRequest, peer: PeerContext) -> DelegatedResultChunkResponse? {
            guard let export = exports[request.transferID],
                export.peerID == peer.peerID,
                request.offset >= 0,
                request.offset <= export.data.count
            else { return nil }
            let end = min(request.offset + request.maxBytes, export.data.count)
            let slice = export.data.subdata(in: request.offset..<end)
            let eof = end >= export.data.count
            if eof { exports.removeValue(forKey: request.transferID) }
            return DelegatedResultChunkResponse(offset: request.offset, data: slice, eof: eof)
        }
    }

    private func connect(
        scope: DeviceLinkScope,
        state: FakeHostState
    ) async throws -> (host: LinkSession, clientSession: LinkSession, client: DeviceLinkClient) {
        let (cPipe, sPipe) = await InMemoryLinkPipe.makePair()
        async let sChTask = SecureChannel.establish(
            over: sPipe, localIdentity: DeviceIdentity(name: "Mac B", kind: .macDesktop), isInitiator: false)
        async let cChTask = SecureChannel.establish(
            over: cPipe, localIdentity: DeviceIdentity(name: "Mac A", kind: .macBook), isInitiator: true)
        let (sCh, cCh) = try await (sChTask, cChTask)
        let host = LinkSession(channel: sCh, grantedScope: scope)
        let clientSession = LinkSession(channel: cCh, grantedScope: scope)
        await host.register(
            AgentRelayCapability(
                onPrepareDelegatedRepo: { req, peer in await state.prepare(req, peer: peer) },
                onUploadDelegatedChunk: { chunk, peer in await state.uploadChunk(chunk, peer: peer) },
                onExportDelegatedResult: { req, peer in await state.exportResult(req, peer: peer) },
                onFetchDelegatedChunk: { req, peer in await state.fetchChunk(req, peer: peer) },
                onRunRemoteAsk: { _, _ in RemoteAskResponse(accepted: false, threadLabel: "", summary: "") }))
        await host.start()
        await clientSession.start()
        return (host, clientSession, DeviceLinkClient(session: clientSession))
    }

    @discardableResult
    private func runGit(_ repo: URL, _ args: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_AUTHOR_NAME"] = "Test"
        env["GIT_AUTHOR_EMAIL"] = "test@localhost"
        env["GIT_COMMITTER_NAME"] = "Test"
        env["GIT_COMMITTER_EMAIL"] = "test@localhost"
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: stderr, as: UTF8.self)
            throw NSError(
                domain: "DelegationExchangeTests", code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed: \(message)"])
        }
        return String(decoding: stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeRepoPair() throws -> (root: URL, repoA: URL, repoB: URL, worktrees: URL) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ohm-delegation-e2e-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let repoA = root.appending(path: "mac-a", directoryHint: .isDirectory)
        let repoB = root.appending(path: "mac-b", directoryHint: .isDirectory)
        let worktrees = root.appending(path: "worktrees", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: repoA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worktrees, withIntermediateDirectories: true)

        try runGit(repoA, "init", "-b", "main")
        try Data("shared root\n".utf8).write(to: repoA.appending(path: "README.md"))
        try runGit(repoA, "add", "README.md")
        try runGit(repoA, "commit", "-m", "root commit")

        try runGit(root, "clone", "--quiet", repoA.path, repoB.path)
        return (root, repoA, repoB, worktrees)
    }

    // MARK: - Tests

    @Test("Round-trip syncs unpushed commit from Mac A to Mac B worktree and imports result ref back")
    func fullRoundTrip() async throws {
        let (root, repoA, repoB, worktrees) = try makeRepoPair()
        defer { try? FileManager.default.removeItem(at: root) }

        let identityA = await WorkspaceFolderFacts.identity(of: repoA.path)
        let identityB = await WorkspaceFolderFacts.identity(of: repoB.path)
        #expect(identityA.matchesRepository(identityB))
        let wireIdentity = DelegatedRepoIdentity(
            repositoryFingerprint: identityA.repositoryFingerprint,
            rootCommitSHA: identityA.rootCommitSHA)

        // Mac A creates an unpushed local commit.
        try Data("unpushed change from Mac A\n".utf8).write(to: repoA.appending(path: "feature.txt"))
        try runGit(repoA, "add", "feature.txt")
        try runGit(repoA, "commit", "-m", "local unpushed commit")
        let commitA = try await DelegatedGitTransfer.headCommit(in: repoA.path)
        #expect(await DelegatedGitTransfer.hasCommit(commitA, in: repoB.path) == false)

        let state = FakeHostState(repoB: repoB.path, worktreesRoot: worktrees)
        let (host, session, client) = try await connect(scope: .approve, state: state)
        defer {
            Task {
                await session.close()
                await host.close()
            }
        }

        let taskID = UUID()

        // Step 1: Initial prepare detects missing commit and returns transferID + knownCommits.
        let firstPrepare = try await client.prepareDelegatedRepo(
            DelegatedRepoSyncRequest(taskID: taskID, identity: wireIdentity, baseCommit: commitA, createWorktree: true))
        #expect(firstPrepare.status == .needsBundle)
        let transferID = try #require(firstPrepare.transferID)
        #expect(firstPrepare.knownCommits?.isEmpty == false)

        // Step 2: Export incremental bundle excluding Mac B's known commit and upload in chunks.
        let baseBundle = try await DelegatedGitTransfer.exportIncrementalBundle(
            head: commitA, excluding: firstPrepare.knownCommits ?? [], in: repoA.path,
            maxBytes: DelegatedGitWire.maxBundleBytes)
        #expect(!baseBundle.isEmpty)
        try await client.uploadDelegatedBundle(baseBundle, transferID: transferID)

        // Step 3: Complete prepare -> imports bundle and creates exact-commit worktree on Mac B.
        let ready = try await client.prepareDelegatedRepo(
            DelegatedRepoSyncRequest(
                taskID: taskID, identity: wireIdentity, baseCommit: commitA, createWorktree: true,
                transferID: transferID))
        #expect(ready.status == .ready)
        let worktreePath = try #require(ready.workspacePath)
        let worktreeURL = URL(filePath: worktreePath)
        #expect(try await DelegatedGitTransfer.headCommit(in: worktreePath) == commitA)
        #expect(
            try String(contentsOf: worktreeURL.appending(path: "feature.txt"), encoding: .utf8)
                == "unpushed change from Mac A\n")

        // Step 4: Repeat prepare for the same commit -> already present, 0 bundle bytes needed!
        let secondTaskID = UUID()
        let zeroBytePrepare = try await client.prepareDelegatedRepo(
            DelegatedRepoSyncRequest(
                taskID: secondTaskID, identity: wireIdentity, baseCommit: commitA, createWorktree: false))
        #expect(zeroBytePrepare.status == .ready)
        #expect(zeroBytePrepare.transferID == nil)

        // Step 5: When worktree has no new commits, result export reports noChanges (0 bytes).
        let noChangeExport = try await client.exportDelegatedResult(
            DelegatedResultExportRequest(taskID: taskID, baseCommit: commitA, workspacePath: worktreePath))
        #expect(noChangeExport.status == .noChanges)
        #expect(noChangeExport.totalBytes == 0)

        // Step 6: Mac B commits work in its isolated worktree.
        try Data("result from Mac B\n".utf8).write(to: worktreeURL.appending(path: "result.txt"))
        try runGit(worktreeURL, "add", "result.txt")
        try runGit(worktreeURL, "commit", "-m", "mac b result commit")
        let commitB = try await DelegatedGitTransfer.headCommit(in: worktreePath)
        #expect(commitB != commitA)

        // Step 7: Mac A exports, downloads, and imports result into refs/ohm/results/<taskID>.
        let export = try await client.exportDelegatedResult(
            DelegatedResultExportRequest(taskID: taskID, baseCommit: commitA, workspacePath: worktreePath))
        #expect(export.status == .exported)
        #expect(export.headCommit == commitB)
        #expect(export.totalBytes > 0)
        #expect(export.diffStat != nil)
        let exportTransferID = try #require(export.transferID)

        let resultBundle = try await client.downloadDelegatedBundle(
            transferID: exportTransferID, expectedBytes: export.totalBytes)
        let resultRef = DelegatedGitWire.resultRef(for: taskID)
        let importedSHA = try await DelegatedGitTransfer.importBundle(
            resultBundle, expectedHead: commitB, intoRef: resultRef, in: repoA.path)
        #expect(importedSHA == commitB)
        #expect(try runGit(repoA, "rev-parse", resultRef) == commitB)
        #expect(try runGit(repoA, "show", "\(resultRef):result.txt") == "result from Mac B")
        // Verify Mac A's primary working tree / HEAD was untouched.
        #expect(try await DelegatedGitTransfer.headCommit(in: repoA.path) == commitA)
    }

    @Test("tabsOnly scope is rejected on every delegated Git RPC")
    func rejectsTabsOnlyScope() async throws {
        let state = FakeHostState(repoB: "/tmp/nonexistent", worktreesRoot: URL(filePath: "/tmp"))
        let (host, session, client) = try await connect(scope: .tabsOnly, state: state)
        defer {
            Task {
                await session.close()
                await host.close()
            }
        }
        let validSHA = String(repeating: "a", count: 40)

        await #expect(throws: DeviceLinkError.self) {
            _ = try await client.prepareDelegatedRepo(
                DelegatedRepoSyncRequest(
                    taskID: UUID(), identity: .init(rootCommitSHA: validSHA), baseCommit: validSHA))
        }
        await #expect(throws: DeviceLinkError.self) {
            _ = try await client.uploadDelegatedBundleChunk(
                DelegatedBundleChunkRequest(transferID: UUID(), offset: 0, data: Data([1, 2, 3]), isLast: true))
        }
        await #expect(throws: DeviceLinkError.self) {
            _ = try await client.exportDelegatedResult(
                DelegatedResultExportRequest(taskID: UUID(), baseCommit: validSHA, workspacePath: "/tmp"))
        }
        await #expect(throws: DeviceLinkError.self) {
            _ = try await client.fetchDelegatedResultChunk(
                DelegatedResultChunkRequest(transferID: UUID(), offset: 0, maxBytes: 1024))
        }
    }

    @Test("Validation enforces 40-char SHAs, refs/ohm/ prefix, and bundle bounds")
    func validatesWireConstraints() {
        let validSHA = "0123456789abcdef0123456789abcdef01234567"
        #expect(DelegatedGitWire.isValidCommitSHA(validSHA))
        #expect(!DelegatedGitWire.isValidCommitSHA("0123456789ABCDEF0123456789abcdef01234567"))
        #expect(!DelegatedGitWire.isValidCommitSHA("deadbeef"))
        #expect(!DelegatedGitWire.isValidCommitSHA(validSHA + "0"))

        #expect(DelegatedGitWire.isValidOhmRef("refs/ohm/results/1234"))
        #expect(!DelegatedGitWire.isValidOhmRef("refs/heads/main"))
        #expect(!DelegatedGitWire.isValidOhmRef("refs/ohm/../heads/main"))
        #expect(!DelegatedGitWire.isValidOhmRef("refs/ohm/"))

        #expect(DelegatedGitWire.maxChunkBytes == 512 * 1024)
        #expect(DelegatedGitWire.maxBundleBytes == 32 * 1024 * 1024)
    }

    @Test("Older peer JSON without delegatedGitVersion or baseCommit decodes cleanly")
    func backwardCompatibility() throws {
        let legacyListJSON = Data(#"{"chats":[],"isComplete":true,"spaceIDs":[]}"#.utf8)
        let list = try DeviceLinkCodec.decoder.decode(RemoteChatList.self, from: legacyListJSON)
        #expect(list.delegatedGitVersion == nil)
        #expect(list.delegationVersion == nil)

        let legacyDelegationJSON = Data(
            """
            {"parentThreadID":"\(UUID().uuidString)","delegatedFrom":{"deviceID":"\(UUID().uuidString)","threadID":"\(UUID().uuidString)","title":"Parent"},"delegatedTaskID":"\(UUID().uuidString)","title":"Child","usesWorktree":true}
            """.utf8)
        let delegation = try DeviceLinkCodec.decoder.decode(RemoteChatDelegation.self, from: legacyDelegationJSON)
        #expect(delegation.baseCommit == nil)
        #expect(delegation.resultRef == nil)
        #expect(delegation.usesWorktree == true)
    }
}
