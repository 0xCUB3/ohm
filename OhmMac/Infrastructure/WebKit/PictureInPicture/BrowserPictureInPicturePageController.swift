import WebKit

@MainActor
final class BrowserPictureInPicturePageController: BrowserPagePictureInPictureController {
    // MARK: - Types

    private struct FrameCandidate {
        let frame: WKFrameInfo
        let documentID: String
        let videoID: String
        let score: Double
        /// Whether the video plays with sound.
        let sounded: Bool

        /// Whether it floats when muted video may float as `includesMuted` says.
        func floats(includesMuted: Bool) -> Bool { sounded || includesMuted }

        /// Whether it floats before `other`: a video with sound first, then
        /// the larger player.
        func precedes(_ other: FrameCandidate) -> Bool {
            sounded != other.sounded ? sounded : score > other.score
        }
    }

    private struct AutomaticRequest {
        let id: UUID
        let candidate: FrameCandidate
        var isCancelled = false
    }

    private protocol BridgeMessage: Decodable {
        var documentID: String { get }

        @MainActor
        func apply(to controller: BrowserPictureInPicturePageController, frame: WKFrameInfo)
    }

    private struct BridgeEnvelope: Decodable {
        let kind: String
    }

    private struct RemovedMessage: BridgeMessage {
        let documentID: String

        @MainActor
        func apply(to controller: BrowserPictureInPicturePageController, frame: WKFrameInfo) {
            controller.removeDocument(documentID)
        }
    }

    private struct RequestMessage: BridgeMessage {
        let documentID: String
        let requestID: String?
        let succeeded: Bool?

        @MainActor
        func apply(to controller: BrowserPictureInPicturePageController, frame: WKFrameInfo) {
            controller.receiveRequestOutcome(
                documentID: documentID, requestID: requestID, succeeded: succeeded == true)
        }
    }

    private struct StateMessage: BridgeMessage {
        let documentID: String
        let active: Bool?
        let eligible: Bool?
        let videoID: String?
        let score: Double?
        let sounded: Bool?

        @MainActor
        func apply(to controller: BrowserPictureInPicturePageController, frame: WKFrameInfo) {
            controller.receiveState(
                documentID: documentID, active: active == true, eligible: eligible == true,
                videoID: videoID, score: score, sounded: sounded == true, frame: frame)
        }
    }

    // MARK: - Static Variables

    /// How long automatic Picture in Picture waits for the page to report a
    /// floating video before it gives up.
    private static let automaticPictureInPictureTimeout: Duration = .seconds(4)
    private static let decoder = JSONDecoder()
    private static let messageDecoders: [String: (Data) -> (any BridgeMessage)?] = [
        "removed": { try? decoder.decode(RemovedMessage.self, from: $0) },
        "request": { try? decoder.decode(RequestMessage.self, from: $0) },
        "state": { try? decoder.decode(StateMessage.self, from: $0) },
    ]

    // MARK: - Variables

    private weak var webView: WKWebView?
    private let coordinator: BrowserAutomaticPictureInPictureCoordinator
    private var candidates: [String: FrameCandidate] = [:]
    private var activeDocuments: Set<String> = [] {
        didSet { residencyProtectionMayHaveChanged() }
    }
    private var nativeIsActive = false {
        didSet { residencyProtectionMayHaveChanged() }
    }
    private var acceptsEvents = true
    private var automaticRequest: AutomaticRequest?
    private(set) var automaticPresentationRequestID: UUID?
    private var completion: (@MainActor (Bool) -> Void)? {
        didSet { residencyProtectionMayHaveChanged() }
    }
    private var timeout: Task<Void, Never>?
    /// Whether the controller kept the page's video on screen when it last
    /// said so.
    private var reportedResidencyProtection = false
    /// Runs when the controller starts or stops keeping the page's video on
    /// screen, so the page reports its media to the core.
    var residencyProtectionChanged: (@MainActor () -> Void)?

    var isPictureInPictureActive: Bool { nativeIsActive || !activeDocuments.isEmpty }
    var canRestoreSource: Bool { acceptsEvents && isPictureInPictureActive }
    var protectsPageResidency: Bool { isPictureInPictureActive || completion != nil }
    func canAutomaticallyEnterPictureInPicture(includesMuted: Bool) -> Bool {
        candidates.values.contains { $0.floats(includesMuted: includesMuted) } && !isPictureInPictureActive
            && webView != nil
    }

    // MARK: - Initializers

    init(webView: WKWebView, coordinator: BrowserAutomaticPictureInPictureCoordinator = .shared) {
        self.webView = webView
        self.coordinator = coordinator
        coordinator.register(self)
        BrowserPictureInPictureContentBridge.shared.register(self, webView: webView)
    }

    // MARK: - Actions - Picture in Picture

    func enterPictureInPicture() {
        coordinator.requestManualEntry(from: self)
    }

    func exitPictureInPicture() {
        guard isPictureInPictureActive else { return }
        webView?.closeAllMediaPresentations(completionHandler: {})
    }

    func requestAutomaticEntry(
        for trigger: BrowserAutomaticPictureInPictureCoordinator.Trigger,
        authorize: @escaping @MainActor () -> Bool
    ) {
        coordinator.request(from: self, for: trigger, authorize: authorize)
    }

    private func residencyProtectionMayHaveChanged() {
        guard protectsPageResidency != reportedResidencyProtection else { return }
        reportedResidencyProtection = protectsPageResidency
        residencyProtectionChanged?()
    }

    func returnToTab(reconcileLateEntry _: @escaping @MainActor () -> Void) {
        coordinator.returnToSource(self)
        // Keep the reservation until the bridge settles this request so a
        // switch away can queue behind its return to inline playback.
        cancelPendingAutomaticEntry()
        refreshCandidates()
    }

    func navigationDidCommit() { acceptsEvents = true }

    private func refreshCandidates() {
        acceptsEvents = true
        // A page with no document yet has no videos, and asking it would start its process before the window shows.
        guard let webView, webView.url != nil else { return }
        webView.evaluateJavaScript(
            "globalThis.__ohmPictureInPicture?.emit(); null",
            in: nil, in: BrowserPictureInPictureContentBridge.contentWorld
        ) { _ in }
    }

    func nativePresentationDidChange(isActive: Bool) {
        nativeIsActive = isActive
        if !isActive {
            automaticPresentationRequestID = nil
            activeDocuments.removeAll()
            if completion == nil { automaticRequest = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                coordinator.presentationEnded(for: self)
            }
        }
    }

    func invalidate() {
        acceptsEvents = false
        coordinator.cancel(self)
        if isPictureInPictureActive { webView?.closeAllMediaPresentations(completionHandler: {}) }
        candidates.removeAll()
        activeDocuments.removeAll()
        nativeIsActive = false
        automaticPresentationRequestID = nil
    }

    func receive(_ message: WKScriptMessage) {
        guard acceptsEvents, message.webView === webView,
            let decoded = Self.decodeMessage(from: message.body)
        else { return }
        decoded.apply(to: self, frame: message.frameInfo)
    }

    private static func decodeMessage(from body: Any) -> (any BridgeMessage)? {
        guard JSONSerialization.isValidJSONObject(body),
            let data = try? JSONSerialization.data(withJSONObject: body),
            let envelope = try? decoder.decode(BridgeEnvelope.self, from: data),
            let decode = messageDecoders[envelope.kind],
            let message = decode(data),
            message.documentID.count <= 64
        else { return nil }
        return message
    }

    private func removeDocument(_ documentID: String) {
        candidates[documentID] = nil
        activeDocuments.remove(documentID)
    }

    private func receiveRequestOutcome(documentID: String, requestID: String?, succeeded: Bool) {
        guard let request = automaticRequest, requestID == request.id.uuidString,
            documentID == request.candidate.documentID
        else { return }
        if succeeded {
            // A success already on its way back can arrive before the
            // cancellation acknowledgement. Keep waiting for that reply.
            guard !request.isCancelled else { return }
            if coordinator.pendingClient === self { automaticPresentationRequestID = request.id }
            activeDocuments.insert(documentID)
        }
        finish(succeeded: succeeded)
    }

    private func receiveState(
        documentID: String,
        active: Bool,
        eligible: Bool,
        videoID: String?,
        score: Double?,
        sounded: Bool,
        frame: WKFrameInfo
    ) {
        if active {
            activeDocuments.insert(documentID)
        } else {
            activeDocuments.remove(documentID)
        }
        guard eligible,
            let videoID, videoID.count <= 32,
            let score, score.isFinite,
            candidates[documentID] != nil || candidates.count < 64
        else {
            candidates[documentID] = nil
            return
        }
        candidates[documentID] = FrameCandidate(
            frame: frame, documentID: documentID, videoID: videoID, score: score, sounded: sounded)
    }

    func beginAutomaticPictureInPicture(includesMuted: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        guard let webView,
            let candidate = candidates.values.filter({ $0.floats(includesMuted: includesMuted) })
                .min(by: { $0.precedes($1) })
        else {
            completion(false)
            return
        }
        let request = AutomaticRequest(id: UUID(), candidate: candidate)
        automaticRequest = request
        self.completion = completion
        // evaluateJavaScript provides the native user-activation context. Keep
        // the request synchronous inside that evaluation; awaiting discovery
        // before requestPictureInPicture can lose the activation.
        let arguments: [Any] = [candidate.documentID, candidate.videoID, request.id.uuidString, includesMuted]
        guard let data = try? JSONSerialization.data(withJSONObject: arguments),
            let encoded = String(data: data, encoding: .utf8)
        else {
            finish(succeeded: false)
            return
        }
        webView.evaluateJavaScript(
            "globalThis.__ohmPictureInPicture?.enter(...\(encoded)) ?? false",
            in: candidate.frame, in: BrowserPictureInPictureContentBridge.contentWorld
        ) { [weak self] result in
            guard let self, self.automaticRequest?.id == request.id else { return }
            switch result {
            case .success(let value) where value as? Bool == true: break
            default: self.finish(succeeded: false)
            }
        }
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: Self.automaticPictureInPictureTimeout) } catch { return }
            guard let self, self.automaticRequest?.id == request.id, self.completion != nil else { return }
            self.cancelAutomaticPictureInPicture()
        }
    }

    func cancelAutomaticPictureInPicture() {
        if let request = automaticRequest {
            // A timed-out or invalidated request cannot keep this document
            // from accepting a new request after the reservation is released.
            webView?.evaluateJavaScript(
                "globalThis.__ohmPictureInPicture?.retire('\(request.id.uuidString)'); null",
                in: request.candidate.frame, in: BrowserPictureInPictureContentBridge.contentWorld
            ) { _ in }
        }
        finish(succeeded: false)
    }

    private func cancelPendingAutomaticEntry() {
        guard let request = automaticRequest, !request.isCancelled else { return }
        automaticRequest?.isCancelled = true
        guard let webView else {
            finish(succeeded: false)
            return
        }
        webView.evaluateJavaScript(
            "globalThis.__ohmPictureInPicture?.cancel('\(request.id.uuidString)') ?? false",
            in: request.candidate.frame, in: BrowserPictureInPictureContentBridge.contentWorld
        ) { [weak self] result in
            guard let self, automaticRequest?.id == request.id else { return }
            if case .success(let value) = result, value as? Bool == true { return }
            finish(succeeded: false)
        }
    }

    private func finish(succeeded: Bool) {
        timeout?.cancel()
        timeout = nil
        let callback = completion
        completion = nil
        automaticRequest = nil
        callback?(succeeded)
    }
}
