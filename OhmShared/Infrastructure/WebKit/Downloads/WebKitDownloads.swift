import Combine
import Foundation
import WebKit

/// Runs WebKit downloads under the core's decisions, staging files locally before moving them quarantined.
@MainActor
final class WebKitDownloads: NSObject {
    // MARK: - Static Variables

    private static let progressInterval: DispatchQueue.SchedulerTimeType.Stride = .milliseconds(100)

    // MARK: - Types

    @MainActor
    private final class Transfer {
        let id = UUID()
        let profileID: UUID
        let pageID: UUID
        let documentGeneration: Int
        weak var page: WebKitEnginePage?
        let startedAt = Date.now
        /// Reconstructed only for the interval between blocking and approval.
        var replay: URLRequest?
        var sourceURL: URL?
        let origin: SiteOrigin?
        let spaceID: UUID?
        let isPrivate: Bool
        let isUserInitiated: Bool
        /// Shows the page that answered a link Ohm took for a file by its
        /// address; nil for a download the link or its server asked for.
        let openPage: (@MainActor () -> Void)?
        var isApprovedRetry = false
        var isExplicitAttachment = false
        var filename: String
        var download: WKDownload?
        var progress: AnyCancellable?
        var received: Int64 = 0
        var total: Int64 = 0
        var isPaused = false
        var destinationPrompt: UUID?
        var staging: URL?
        var destination: URL?
        var isCanceling = false
        var isMovingIn = false
        var hasEnded = false
        var engineID: String { id.uuidString }

        init(
            page: WebKitEnginePage, download: WKDownload, origin: SiteOrigin?, spaceID: UUID?, userInitiated: Bool,
            documentGeneration: Int, openPage: (@MainActor () -> Void)?
        ) {
            let request = download.originalRequest
            profileID = page.profileID
            pageID = page.id
            self.documentGeneration = documentGeneration
            self.page = page
            sourceURL = request?.url
            self.origin = origin
            self.spaceID = spaceID
            isPrivate = page.isPrivate
            isUserInitiated = userInitiated
            self.openPage = openPage
            filename = request?.url?.lastPathComponent.nilIfEmpty ?? "download"
        }
    }

    private struct AutomaticScope: Hashable {
        let pageID: UUID
        let origin: SiteOrigin
    }

    // MARK: - Variables

    private unowned let binding: WebKitEngineBinding
    private let place: @MainActor (URL, URL, BrowserDownloadQuarantine) async throws -> URL
    private var transfers: [String: Transfer] = [:]
    private var byDownload: [ObjectIdentifier: Transfer] = [:]
    private var destinations: [UUID: CheckedContinuation<String?, Never>] = [:]
    private var automaticAllowances: [AutomaticScope: Bool] = [:]
    private var documentGenerations: [UUID: Int] = [:]

    #if DEBUG || OHM_TEST_FIXTURES
        var activeIDs: Set<String> { Set(transfers.keys) }
        var destinationIDs: Set<UUID> { Set(destinations.keys) }
        var blockedIDs: Set<String> { Set(transfers.values.filter { $0.replay != nil }.map(\.engineID)) }
    #endif

    // MARK: - Initializers

    init(
        binding: WebKitEngineBinding,
        place: @escaping @MainActor (URL, URL, BrowserDownloadQuarantine) async throws -> URL = {
            try await BrowserDownloadTransfer.finish(from: $0, to: $1, quarantine: $2)
        }
    ) {
        self.binding = binding
        self.place = place
        super.init()
    }

    // MARK: - Actions - Starting

    /// Runs `download` as the engine's own. With `openPage`, the link was only
    /// taken for a file: nothing is reported until the server answers, and an
    /// answer that is a web page goes to `openPage` instead of a file.
    func start(
        _ download: WKDownload, from page: WebKitEnginePage, isUserInitiated: Bool,
        openPage: (@MainActor () -> Void)? = nil
    ) {
        guard byDownload[ObjectIdentifier(download)] == nil else { return }
        let transfer = Transfer(
            page: page, download: download, origin: Self.origin(of: download, in: page.webView),
            spaceID: binding.core?.state.pages[page.id]?.spaceID,
            userInitiated: Self.isUserInitiated(download) || isUserInitiated,
            documentGeneration: documentGenerations[page.id, default: 0], openPage: openPage)
        transfers[transfer.engineID] = transfer
        register(download, for: transfer)
        if openPage == nil { report(transfer, .preparing) }
    }

    func resetAutomaticSequence(of pageID: UUID) {
        documentGenerations[pageID, default: 0] += 1
        automaticAllowances = automaticAllowances.filter { $0.key.pageID != pageID }
        for transfer in transfers.values where transfer.pageID == pageID && transfer.replay != nil {
            end(transfer, .failed, detail: "Reload the original page, then try the download again.")
        }
    }

    private func register(_ download: WKDownload, for transfer: Transfer) {
        transfer.download = download
        byDownload[ObjectIdentifier(download)] = transfer
        download.delegate = self
        let p = download.progress
        transfer.progress = Publishers.CombineLatest3(
            p.publisher(for: \.completedUnitCount, options: [.initial, .new]),
            p.publisher(for: \.totalUnitCount, options: [.initial, .new]),
            p.publisher(for: \.isPaused, options: [.initial, .new])
        )
        .receive(on: DispatchQueue.main)
        .removeDuplicates { $0 == $1 }
        .throttle(for: Self.progressInterval, scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self, weak transfer] received, total, paused in
            MainActor.assumeIsolated {
                guard let self, let transfer, transfer.download === download, !transfer.isCanceling,
                    transfer.destination != nil
                else {
                    return
                }
                transfer.received = received
                transfer.total = total
                transfer.isPaused = paused
                self.report(transfer, .downloading)
            }
        }
    }

    // MARK: - Actions - Commands

    func settle(_ settlement: SettleDownloadDestination) {
        resumeDestination(settlement.promptID, with: settlement.path)
    }
    func remove(_ engineID: String) {
        guard let transfer = transfers.removeValue(forKey: engineID) else { return }
        cancel(transfer)
        if !transfer.isMovingIn { end(transfer, .canceled) }
    }
    func cancel(_ engineID: String) {
        if let transfer = transfers[engineID] { cancel(transfer) }
    }
    private func cancel(_ transfer: Transfer) {
        guard !transfer.hasEnded, !transfer.isCanceling else { return }
        transfer.isCanceling = true
        // The move may still succeed. Its owner must remove the placed file before ending.
        guard !transfer.isMovingIn else { return }
        guard let download = transfer.download else { return end(transfer, .canceled) }
        if let prompt = transfer.destinationPrompt { resumeDestination(prompt, with: nil) }
        download.cancel { [weak self, weak transfer] _ in
            guard let self, let transfer else { return }
            self.end(transfer, .canceled)
        }
    }
    func approve(_ engineID: String) {
        guard let transfer = transfers[engineID], !transfer.hasEnded, !transfer.isCanceling,
            let request = transfer.replay
        else { return }
        transfer.replay = nil
        guard let webView = transfer.page?.webView else {
            return end(transfer, .failed, detail: "Reload the original page, then try the download again.")
        }
        transfer.isApprovedRetry = true
        webView.startDownload(using: request) { [weak self, weak transfer] download in
            guard let self, let transfer, self.transfers[engineID] === transfer, !transfer.hasEnded,
                !transfer.isCanceling
            else {
                download.cancel { _ in }
                return
            }
            self.register(download, for: transfer)
            self.report(transfer, .preparing)
        }
    }
    private func resumeDestination(_ promptID: UUID, with path: String?) {
        destinations.removeValue(forKey: promptID)?.resume(returning: path)
    }

    // MARK: - Actions - Destination

    fileprivate func destination(
        for download: WKDownload, response: URLResponse, suggestedFilename: String
    ) async -> URL? {
        guard let transfer = byDownload[ObjectIdentifier(download)] else { return nil }
        transfer.isExplicitAttachment = BrowserNavigationResponseIntent.requestsDownload(response)
        if let openPage = transfer.openPage, !transfer.isApprovedRetry {
            guard !BrowserNavigationResponseIntent.bringsPage(response) else {
                // The core never heard of it, so it ends without a report.
                transfers[transfer.engineID] = nil
                end(transfer, .canceled)
                openPage()
                return nil
            }
            report(transfer, .preparing)
        }
        let allowed = await allowsAutomatically(transfer)
        guard transfer.download === download, !transfer.hasEnded, !transfer.isCanceling else { return nil }
        guard allowed else {
            block(transfer, download)
            return nil
        }
        let promptID = UUID()
        transfer.destinationPrompt = promptID
        let path: String? = await withCheckedContinuation { continuation in
            destinations[promptID] = continuation
            let facts = DownloadRiskFacts(suggestedFilename: suggestedFilename, mimeType: response.mimeType)
            let host = (response.url ?? transfer.sourceURL)?.host()
            binding.report(
                EngineDownloadDestinationRequested(
                    promptID: promptID, download: snapshot(transfer, .preparing), suggestedFilename: suggestedFilename,
                    forcesPrompt: false, facts: facts, userInitiated: transfer.isUserInitiated, sourceHost: host))
        }
        transfer.destinationPrompt = nil
        guard !transfer.hasEnded, transfer.download === download else { return nil }
        guard let path, !transfer.isCanceling else {
            end(transfer, .canceled)
            return nil
        }
        let destination = URL(fileURLWithPath: path)
        do {
            let staging = try Self.stagingDirectory()
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            transfer.staging = BrowserDownloadTransfer.stagingURL(
                itemID: transfer.id, suggestedFilename: suggestedFilename, directory: staging)
        } catch {
            end(transfer, .failed, interruption: .fileAccess, detail: error.localizedDescription)
            return nil
        }
        transfer.destination = destination
        transfer.filename = destination.lastPathComponent
        report(transfer, .downloading)
        return transfer.staging
    }
    private func allowsAutomatically(_ transfer: Transfer) async -> Bool {
        guard let origin = transfer.origin, let spaceID = transfer.spaceID else {
            return transfer.isUserInitiated || transfer.isApprovedRetry
        }
        let query = SiteDecision(spaceID: spaceID, origin: origin, permission: .automaticDownloads, detail: nil)
        let saved = (try? binding.core?.query(query))?.decision ?? .denyPersistently
        let scope = AutomaticScope(pageID: transfer.pageID, origin: origin)
        let verdict = AutomaticDownloadCheck(
            userInitiated: transfer.isUserInitiated, userApprovedRetry: transfer.isApprovedRetry,
            savedDecision: saved, hasAllowedAutomaticDownload: automaticAllowances[scope] ?? false
        ).verdict
        automaticAllowances[scope] = verdict.hasAllowedAutomaticDownload
        return await verdict.action.settle(on: WebKitAutomaticDownloadRequest(page: transfer.page, origin: origin))
    }
    private func block(_ transfer: Transfer, _ download: WKDownload) {
        guard transfer.page != nil, !transfer.isApprovedRetry,
            transfer.documentGeneration == documentGenerations[transfer.pageID, default: 0],
            let request = download.originalRequest?.replayableDownloadRequest
        else { return end(transfer, .failed, detail: "Reload the original page, then try the download again.") }
        forget(download, of: transfer)
        transfer.replay = request
        report(transfer, .blocked)
    }

    // MARK: - Actions - Ending

    fileprivate func finish(_ download: WKDownload) {
        guard let transfer = byDownload[ObjectIdentifier(download)] else { return }
        guard !transfer.isCanceling else { return end(transfer, .canceled) }
        forget(download, of: transfer)
        guard let staging = transfer.staging, let destination = transfer.destination else {
            let detail = "The completed download has no destination."
            return end(transfer, .failed, interruption: .fileAccess, detail: detail)
        }
        let size = try? staging.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
        if !transfer.isUserInitiated, !transfer.isApprovedRetry, !transfer.isExplicitAttachment, size == 0 {
            try? FileManager.default.removeItem(at: staging)
            return end(transfer, .canceled)
        }
        let sourceLink = transfer.isPrivate ? nil : transfer.sourceURL.flatMap { binding.core?.linkToCopy($0) }
        let quarantine = BrowserDownloadQuarantine(sourceLink: sourceLink)
        transfer.isMovingIn = true
        Task { @MainActor in
            do {
                let placed = try await place(staging, destination, quarantine)
                guard !transfer.isCanceling else {
                    try? FileManager.default.removeItem(at: placed)
                    return end(transfer, .canceled)
                }
                transfer.destination = placed
                transfer.filename = placed.lastPathComponent
                transfer.received = size ?? transfer.received
                transfer.total = max(transfer.total, transfer.received)
                end(transfer, .finished)
            } catch  where transfer.isCanceling {
                end(transfer, .canceled)
            } catch {
                end(transfer, .failed, interruption: .fileAccess, detail: error.localizedDescription)
            }
        }
    }
    fileprivate func fail(_ download: WKDownload, error: any Error) {
        guard let transfer = byDownload[ObjectIdentifier(download)] else { return }
        if transfer.isCanceling || (error as? URLError)?.code == .cancelled {
            end(transfer, .canceled)
        } else {
            end(transfer, .failed, interruption: Self.interruption(of: error), detail: error.localizedDescription)
        }
    }
    private func forget(_ download: WKDownload, of transfer: Transfer) {
        byDownload[ObjectIdentifier(download)] = nil
        guard transfer.download === download else { return }
        download.delegate = nil
        transfer.download = nil
        transfer.progress?.cancel()
        transfer.progress = nil
    }
    private func end(
        _ transfer: Transfer, _ state: EngineDownloadState, interruption: EngineDownloadInterruption? = nil,
        detail: String? = nil
    ) {
        guard !transfer.hasEnded else { return }
        transfer.hasEnded = true
        if let download = transfer.download { forget(download, of: transfer) }
        if let prompt = transfer.destinationPrompt { resumeDestination(prompt, with: nil) }
        transfer.destinationPrompt = nil
        if state != .finished, let staging = transfer.staging { try? FileManager.default.removeItem(at: staging) }
        transfer.staging = nil
        transfer.replay = nil
        transfer.sourceURL = nil
        // Removal already erased the core's record. A late callback must not recreate it.
        guard transfers[transfer.engineID] === transfer else { return }
        report(transfer, state, interruption: interruption, detail: detail)
        transfers[transfer.engineID] = nil
    }

    // MARK: - Actions - Sign-in

    fileprivate func answer(
        _ challenge: URLAuthenticationChallenge, for download: WKDownload,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let page = byDownload[ObjectIdentifier(download)]?.page
        WebKitSignInResponder(challenge: challenge, page: page, session: nil, completionHandler: completionHandler)
            .answer()
    }

    // MARK: - Actions - Reports

    private func report(
        _ transfer: Transfer, _ state: EngineDownloadState, interruption: EngineDownloadInterruption? = nil,
        detail: String? = nil
    ) {
        let download = snapshot(transfer, state, interruption: interruption, detail: detail)
        binding.report(EngineDownloadChanged(download: download))
    }
    private func snapshot(
        _ transfer: Transfer, _ state: EngineDownloadState, interruption: EngineDownloadInterruption? = nil,
        detail: String? = nil
    ) -> EngineDownload {
        EngineDownload(
            downloadID: transfer.engineID, profileID: transfer.profileID, sourcePageID: transfer.pageID,
            filename: transfer.filename, path: transfer.destination?.path, received: transfer.received,
            total: transfer.total, startedAt: transfer.startedAt, restored: false, paused: transfer.isPaused,
            state: state, warning: nil, interruption: interruption, failureDetail: detail,
            approvalToken: state == .blocked ? transfer.engineID : "", canPause: false, canResume: false)
    }

    // MARK: - Actions - Facts

    /// Prefers the current document's site over the originating frame's or file's URL after redirects.
    private static func origin(of download: WKDownload, in webView: WKWebView) -> SiteOrigin? {
        if let origin = webView.backForwardList.currentItem.flatMap({ SiteOrigin(url: $0.url) }) { return origin }
        if #available(macOS 15.2, *) {
            let frameOrigin = SiteOrigin(download.originatingFrame.securityOrigin)
            if !frameOrigin.host.isEmpty { return frameOrigin }
        }
        return download.originalRequest?.url.flatMap(SiteOrigin.init(url:))
    }
    private static func isUserInitiated(_ download: WKDownload) -> Bool {
        if #available(macOS 15.2, *) { download.isUserInitiated } else { false }
    }
    private static func stagingDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = root.appendingPathComponent(ProductIdentity.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("Download Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
    private static func interruption(of error: any Error) -> EngineDownloadInterruption {
        let error = error as NSError
        if error.domain == NSURLErrorDomain {
            return switch URLError.Code(rawValue: error.code) {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
                .dnsLookupFailed, .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed:
                .network
            case .badServerResponse, .resourceUnavailable, .fileDoesNotExist, .zeroByteResource: .server
            case .cannotCreateFile, .cannotOpenFile, .cannotWriteToFile, .noPermissionsToReadFile: .fileAccess
            default: .other
            }
        }
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError
            || error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC)
        {
            return .noSpace
        }
        return .other
    }
}

extension WebKitDownloads: WKDownloadDelegate {
    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String
    ) async -> URL? { await destination(for: download, response: response, suggestedFilename: suggestedFilename) }
    func downloadDidFinish(_ download: WKDownload) { finish(download) }
    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        fail(download, error: error)
    }
    func download(
        _ download: WKDownload, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) { answer(challenge, for: download, completionHandler: completionHandler) }
}
