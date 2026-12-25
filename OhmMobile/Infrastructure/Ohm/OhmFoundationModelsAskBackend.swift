import Foundation
import OhmCore

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Runs Ask turns directly on-device on iOS 26+ and iPadOS 26+ via Apple's `FoundationModels` framework.
/// Never touches `SystemLanguageModel.default` when AI features are disabled or until queried/invoked.
@MainActor
final class OhmFoundationModelsAskBackend: BrowserAskBackend, LocalAskAvailabilityChecking {
    // MARK: - Types

    private enum TurnErrorClassification {
        case contextExceeded
        case message(String)
    }

    private final class SessionBox {
        let value: Any

        init(_ value: Any) {
            self.value = value
        }
    }

    // MARK: - Static Variables

    static let providerID = "apple-intelligence"
    static let modelID = "apple-on-device"
    static let resolvedModelName = "Apple Intelligence"
    private static let maxPromptCharacters = 8_000
    private static let retryPromptCharacters = 3_000
    private static let maxPageContextCharacters = 2_400
    private static let instructions =
        "You are Ohm, a concise, helpful on-device browser assistant. Answer directly in plain language."
    private static let contextExceededMessage = String(
        localized: "That request is too long for on-device Apple Intelligence. Try a shorter prompt or pair a Mac.")
    private static let guardrailMessage = String(
        localized: "Apple Intelligence couldn’t answer that request because of its safety guidelines.")
    private static let refusalMessage = String(
        localized: "Apple Intelligence declined to answer that request.")
    private static let rateLimitedMessage = String(
        localized: "Apple Intelligence is temporarily busy. Please try again.")
    private static let unsupportedLanguageMessage = String(
        localized: "This language isn’t supported by on-device Apple Intelligence.")
    private static let assetsUnavailableMessage = String(
        localized: "On-device Apple Intelligence models aren’t ready right now. Try again shortly.")
    private static let unsupportedOSMessage = String(
        localized: "On-device Apple Intelligence requires iOS 26 or later.")
    private static let aiDisabledMessage = String(
        localized: "Turn on Ask in Settings to use on-device Apple Intelligence.")
    private static let privateSpaceMessage = String(
        localized: "Ask isn’t available in Private Browsing.")

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
            if #available(iOS 26.0, *) {
                return SystemLanguageModel.default.availability == .available
            }
        #endif
        return false
    }

    // MARK: - Variables

    private let isPrivateSpace: @MainActor (UUID?) -> Bool
    private var sessions: [UUID: SessionBox] = [:]
    private var activeTasks: [UUID: (turnID: UUID, task: Task<Void, Never>)] = [:]

    var isAvailableLocally: Bool {
        OhmAIFeatures.shared.isEnabled && Self.isAvailable
    }

    // MARK: - Initializers

    init(isPrivateSpace: @escaping @MainActor (UUID?) -> Bool = { _ in false }) {
        self.isPrivateSpace = isPrivateSpace
    }

    // MARK: - Actions - Providers

    func providers() async -> [BrowserAskProvider] {
        guard isAvailableLocally else { return [] }
        return [
            BrowserAskProvider(
                id: Self.providerID,
                title: Self.resolvedModelName,
                symbol: "apple.intelligence",
                models: [
                    BrowserAskModel(
                        id: Self.modelID,
                        title: String(localized: "On-Device"),
                        efforts: [BrowserAskEffort(id: "off", title: String(localized: "Off"))],
                        defaultEffortID: "off",
                        isDefault: true
                    )
                ],
                isReady: true
            )
        ]
    }

    // MARK: - Actions - Turns

    func run(_ request: BrowserAskTurnRequest) -> AsyncStream<BrowserAskEvent> {
        if let prior = activeTasks[request.threadID] {
            prior.task.cancel()
        }
        return AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                await self.runTurn(request, continuation: continuation)
                if self.activeTasks[request.threadID]?.turnID == request.turnID {
                    self.activeTasks.removeValue(forKey: request.threadID)
                }
                continuation.finish()
            }
            self.activeTasks[request.threadID] = (request.turnID, task)
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func stop(threadID: UUID, turnID: UUID, remoteSessionID _: UUID?, hostDeviceID _: UUID?) async {
        guard let active = activeTasks[threadID], active.turnID == turnID else { return }
        active.task.cancel()
        activeTasks.removeValue(forKey: threadID)
    }

    @discardableResult
    func answer(approvalID _: UUID, allowed _: Bool, always _: Bool, hostDeviceID _: UUID?) async -> Bool {
        false
    }

    func forget(threadID: UUID) {
        if let active = activeTasks.removeValue(forKey: threadID) {
            active.task.cancel()
        }
        sessions.removeValue(forKey: threadID)
    }

    func shutdown() async {
        for active in activeTasks.values {
            active.task.cancel()
        }
        activeTasks.removeAll()
        sessions.removeAll()
    }

    // MARK: - Helpers

    private func runTurn(
        _ request: BrowserAskTurnRequest,
        continuation: AsyncStream<BrowserAskEvent>.Continuation
    ) async {
        guard OhmAIFeatures.shared.isEnabled else {
            continuation.yield(.failed(Self.aiDisabledMessage))
            return
        }
        guard !isPrivateSpace(request.spaceID) else {
            continuation.yield(.failed(Self.privateSpaceMessage))
            return
        }
        #if canImport(FoundationModels)
            guard #available(iOS 26.0, *) else {
                continuation.yield(.failed(Self.unsupportedOSMessage))
                return
            }
            switch SystemLanguageModel.default.availability {
            case .available:
                break
            case .unavailable(let reason):
                continuation.yield(.failed(Self.unavailableMessage(for: reason)))
                return
            @unknown default:
                continuation.yield(.failed(Self.unsupportedOSMessage))
                return
            }

            let session = acquireSession(for: request.threadID)
            let initialPrompt = Self.compactPrompt(for: request, limit: Self.maxPromptCharacters)
            continuation.yield(.modelResolved(Self.resolvedModelName))

            switch await stream(session: session, prompt: initialPrompt, continuation: continuation) {
            case .completed(let finalText):
                continuation.yield(.completed(finalText))
            case .stopped:
                continuation.yield(.stopped)
            case .failed(.contextExceeded):
                sessions.removeValue(forKey: request.threadID)
                let fresh = LanguageModelSession(instructions: Self.instructions)
                sessions[request.threadID] = SessionBox(fresh)
                let retryPrompt = Self.compactPrompt(for: request, limit: Self.retryPromptCharacters)
                switch await stream(session: fresh, prompt: retryPrompt, continuation: continuation) {
                case .completed(let finalText):
                    continuation.yield(.completed(finalText))
                case .stopped:
                    continuation.yield(.stopped)
                case .failed(.contextExceeded):
                    continuation.yield(.failed(Self.contextExceededMessage))
                case .failed(.message(let message)):
                    continuation.yield(.failed(message))
                }
            case .failed(.message(let message)):
                continuation.yield(.failed(message))
            }
        #else
            continuation.yield(.failed(Self.unsupportedOSMessage))
        #endif
    }

    private static func compactPrompt(for request: BrowserAskTurnRequest, limit: Int) -> String {
        var sections: [String] = []
        if let page = request.page {
            var pageLines: [String] = []
            if !page.title.isEmpty { pageLines.append("Page: \(page.title)") }
            if let address = page.address, !address.isEmpty { pageLines.append("URL: \(address)") }
            if let selection = page.selection, !selection.isEmpty {
                pageLines.append("Selected text:\n\(boundedTail(selection, limit: maxPageContextCharacters))")
            }
            if !pageLines.isEmpty {
                sections.append(pageLines.joined(separator: "\n"))
            }
        }
        sections.append(request.prompt.trimmingCharacters(in: .whitespacesAndNewlines))
        return boundedTail(sections.joined(separator: "\n\n"), limit: limit)
    }

    private static func boundedTail(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 0 else { return text }
        let marker = "…\n\n"
        guard limit > marker.count else { return String(text.suffix(limit)) }
        let tail = text.suffix(limit - marker.count)
        if let paragraphBreak = tail.range(of: "\n\n") {
            let sliced = tail[paragraphBreak.upperBound...]
            if !sliced.isEmpty {
                return marker + String(sliced)
            }
        }
        return marker + String(tail)
    }

    private static func appendedDelta(previous: String, current: String) -> String {
        guard !current.isEmpty else { return "" }
        if previous.isEmpty { return current }
        guard current.hasPrefix(previous) else { return "" }
        return String(current.dropFirst(previous.count))
    }

    #if canImport(FoundationModels)
        private enum StreamOutcome {
            case completed(String)
            case stopped
            case failed(TurnErrorClassification)
        }

        @available(iOS 26.0, *)
        private func acquireSession(for threadID: UUID) -> LanguageModelSession {
            if let existing = sessions[threadID]?.value as? LanguageModelSession {
                return existing
            }
            let created = LanguageModelSession(instructions: Self.instructions)
            sessions[threadID] = SessionBox(created)
            return created
        }

        @available(iOS 26.0, *)
        private func stream(
            session: LanguageModelSession,
            prompt: String,
            continuation: AsyncStream<BrowserAskEvent>.Continuation
        ) async -> StreamOutcome {
            var previousText = ""
            do {
                let responseStream = session.streamResponse(to: prompt)
                for try await snapshot in responseStream {
                    if Task.isCancelled {
                        return .stopped
                    }
                    let current = snapshot.content
                    let delta = Self.appendedDelta(previous: previousText, current: current)
                    if !delta.isEmpty {
                        previousText += delta
                        continuation.yield(.textDelta(delta))
                    } else if current.count > previousText.count {
                        previousText = current
                    }
                }
                return .completed(previousText)
            } catch is CancellationError {
                return .stopped
            } catch {
                if Task.isCancelled {
                    return .stopped
                }
                return .failed(Self.classifyError(error))
            }
        }

        @available(iOS 26.0, *)
        private static func unavailableMessage(
            for reason: SystemLanguageModel.Availability.UnavailableReason
        ) -> String {
            switch reason {
            case .deviceNotEligible:
                return String(localized: "This device doesn’t support on-device Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return String(localized: "Turn on Apple Intelligence in Settings to use on-device Ask.")
            case .modelNotReady:
                return assetsUnavailableMessage
            @unknown default:
                return String(localized: "Apple Intelligence isn’t available on this device right now.")
            }
        }

        @available(iOS 26.0, *)
        private static func classifyError(_ error: Error) -> TurnErrorClassification {
            if #available(iOS 27.0, *), let lmError = error as? LanguageModelError {
                switch lmError {
                case .contextSizeExceeded:
                    return .contextExceeded
                case .guardrailViolation:
                    return .message(guardrailMessage)
                case .refusal:
                    return .message(refusalMessage)
                case .rateLimited:
                    return .message(rateLimitedMessage)
                case .unsupportedLanguageOrLocale:
                    return .message(unsupportedLanguageMessage)
                default:
                    return .message(lmError.localizedDescription)
                }
            }
            return classifyLegacyGenerationError(error)
        }

        @available(iOS 26.0, *)
        @available(iOS, deprecated: 27.0)
        private static func classifyLegacyGenerationError(_ error: Error) -> TurnErrorClassification {
            guard let genError = error as? LanguageModelSession.GenerationError else {
                return .message(error.localizedDescription)
            }
            switch genError {
            case .exceededContextWindowSize:
                return .contextExceeded
            case .assetsUnavailable:
                return .message(assetsUnavailableMessage)
            case .guardrailViolation:
                return .message(guardrailMessage)
            case .refusal:
                return .message(refusalMessage)
            case .rateLimited:
                return .message(rateLimitedMessage)
            case .unsupportedLanguageOrLocale:
                return .message(unsupportedLanguageMessage)
            default:
                return .message(genError.localizedDescription)
            }
        }
    #endif
}
