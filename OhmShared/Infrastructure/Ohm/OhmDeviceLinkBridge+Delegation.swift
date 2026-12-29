import Foundation
import OhmCore
import OhmDeviceLink

extension OhmDeviceLinkBridge {
    // MARK: - Actions - Multi-Mac Git Delegation

    /// Calls `git.syncBase` on paired Mac `id`. Never retries automatically because the call carries
    /// session-bound transfer state.
    func prepareDelegatedRepo(
        _ request: DelegatedRepoSyncRequest, on id: UUID
    ) async throws -> DelegatedRepoSyncResponse {
        try await call(id, retryOnTransportError: false) {
            try await $0.prepareDelegatedRepo(request)
        }
    }

    /// Ensures `baseCommit` is available on paired Mac `id` with minimal transferred bytes:
    /// asks the destination first (0 bundle bytes when it already has or fetches the commit from origin),
    /// and lazily invokes `bundleProvider` only when an incremental bundle upload is required.
    func syncDelegatedBase(
        taskID: UUID,
        identity: DelegatedRepoIdentity,
        baseCommit: String,
        workspacePath: String? = nil,
        createWorktree: Bool = true,
        branch: String? = nil,
        bundleProvider: @Sendable (_ knownCommits: [String]) async throws -> Data,
        on id: UUID
    ) async throws -> DelegatedRepoSyncResponse {
        guard DelegatedGitWire.isValidCommitSHA(baseCommit) else {
            return DelegatedRepoSyncResponse(status: .refused, message: "Invalid base commit SHA.")
        }
        let initial = DelegatedRepoSyncRequest(
            taskID: taskID, identity: identity, baseCommit: baseCommit,
            workspacePath: workspacePath, createWorktree: createWorktree, branch: branch)
        let first = try await prepareDelegatedRepo(initial, on: id)
        guard first.status == .needsBundle, let transferID = first.transferID else {
            return first
        }
        let bundle = try await bundleProvider(first.knownCommits ?? [])
        guard !bundle.isEmpty else {
            return DelegatedRepoSyncResponse(
                status: .refused, message: "Could not export incremental Git bundle for the base commit.")
        }
        guard bundle.count <= DelegatedGitWire.maxBundleBytes else {
            return DelegatedRepoSyncResponse(
                status: .refused,
                message:
                    "Incremental Git bundle (\(bundle.count) bytes) exceeds the \(DelegatedGitWire.maxBundleBytes)-byte limit."
            )
        }
        try await call(id, retryOnTransportError: false) {
            try await $0.uploadDelegatedBundle(bundle, transferID: transferID)
        }
        let commit = DelegatedRepoSyncRequest(
            taskID: taskID, identity: identity, baseCommit: baseCommit,
            workspacePath: first.workspacePath ?? workspacePath, createWorktree: createWorktree,
            branch: branch, transferID: transferID)
        return try await prepareDelegatedRepo(commit, on: id)
    }

    /// Requests an incremental result bundle for commits ahead of `baseCommit` from paired Mac `id`
    /// and downloads it in bounded chunks (<= 512 KiB chunks, <= 32 MiB total).
    func fetchDelegatedResult(
        taskID: UUID, baseCommit: String, workspacePath: String, on id: UUID
    ) async throws -> (response: DelegatedResultExportResponse, bundle: Data?) {
        guard DelegatedGitWire.isValidCommitSHA(baseCommit) else {
            return (DelegatedResultExportResponse(status: .refused, message: "Invalid base commit SHA."), nil)
        }
        let request = DelegatedResultExportRequest(
            taskID: taskID, baseCommit: baseCommit, workspacePath: workspacePath)
        let response = try await call(id, retryOnTransportError: false) {
            try await $0.exportDelegatedResult(request)
        }
        guard response.status == .exported, let transferID = response.transferID, response.totalBytes > 0 else {
            return (response, nil)
        }
        guard response.totalBytes <= DelegatedGitWire.maxBundleBytes else {
            return (
                DelegatedResultExportResponse(
                    status: .refused, headCommit: response.headCommit, totalBytes: response.totalBytes,
                    message:
                        "Result Git bundle (\(response.totalBytes) bytes) exceeds the \(DelegatedGitWire.maxBundleBytes)-byte limit."
                ),
                nil
            )
        }
        let data = try await call(id, retryOnTransportError: false) {
            try await $0.downloadDelegatedBundle(transferID: transferID, expectedBytes: response.totalBytes)
        }
        return (response, data)
    }
}
