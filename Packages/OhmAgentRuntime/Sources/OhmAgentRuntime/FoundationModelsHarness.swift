import Foundation
import OhmCore

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Runs Ask turns directly on-device via Apple's `FoundationModels` framework on macOS 26+.
/// Never touches `SystemLanguageModel.default` until availability is queried or a turn starts.
public actor FoundationModelsHarness: HarnessTransport {
    // MARK: - Types

    public enum Availability: Sendable, Equatable {
        case available
        case unavailable(String)
        case unsupportedOS
    }

    private enum TurnErrorClassification: Sendable, Equatable {
        case contextExceeded
        case message(String)
    }

    private struct WarmSession: Sendable {
        let sessionID: UUID
        let instructions: String
        let box: SessionBox
    }

    private final class SessionBox: @unchecked Sendable {
        let value: Any

        init(_ value: Any) {
            self.value = value
        }
    }

    // MARK: - Static Variables

    public static let providerID = "apple-intelligence"
    public static let builtinExecutablePath = "builtin://foundation-models"
    public static let defaultModelID = "apple-on-device"
    public static let resolvedModelName = "Apple Intelligence"
    static let maxInstructionsCharacters = 1_200
    static let maxPromptCharacters = 8_000
    static let retryPromptCharacters = 3_000

    private static let defaultInstructions =
        "You are Ohm, a concise, helpful on-device browser assistant. Answer directly in plain language."
    private static let contextExceededMessage =
        "That request is too long for on-device Apple Intelligence. Try a shorter prompt or switch to another agent."
    private static let guardrailMessage =
        "Apple Intelligence couldn’t answer that request because of its safety guidelines."
    private static let refusalMessage =
        "Apple Intelligence declined to answer that request."
    private static let rateLimitedMessage =
        "Apple Intelligence is temporarily busy. Please try again."
    private static let unsupportedLanguageMessage =
        "This language isn’t supported by on-device Apple Intelligence."
    private static let assetsUnavailableMessage =
        "On-device Apple Intelligence models aren’t ready right now. Try again shortly."
    private static let unsupportedOSMessage =
        "On-device Apple Intelligence requires macOS 26 or later."

    public static var availability: Availability {
        #if canImport(FoundationModels)
            if #available(macOS 26.0, *) {
                switch SystemLanguageModel.default.availability {
                case .available:
                    return .available
                case .unavailable(let reason):
                    return .unavailable(unavailableMessage(for: reason))
                @unknown default:
                    return .unavailable("Apple Intelligence isn’t available on this Mac right now.")
                }
            }
        #endif
        return .unsupportedOS
    }

    public static var isAvailable: Bool {
        availability == .available
    }

    // MARK: - Variables

    public nonisolated let kind: HarnessKind = .foundationModels
    private var warmSession: WarmSession?
    private var activeTask: Task<Void, Never>?
    private var turnGeneration: UInt64 = 0

    public var hasWarmSession: Bool {
        warmSession != nil
    }

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions

    public static func discoveredHarness() -> DiscoveredHarness {
        DiscoveredHarness(
            name: providerID,
            executablePath: builtinExecutablePath,
            authStatus: .authenticated,
            providerID: providerID,
            baseKindID: providerID,
            version: "on-device",
            authDetail: "On-device"
        )
    }

    public func canResumeSession(sessionID: UUID) async -> Bool {
        warmSession?.sessionID == sessionID
    }

    public func interrupt() async -> Bool {
        guard let activeTask else { return false }
        activeTask.cancel()
        self.activeTask = nil
        return true
    }

    public func stop() async {
        activeTask?.cancel()
        activeTask = nil
        warmSession = nil
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        activeTask?.cancel()
        turnGeneration &+= 1
        let generation = turnGeneration
        let (stream, continuation) = AsyncStream<HarnessEvent>.makeStream()
        let task = Task { [weak self] in
            guard let self else {
                continuation.finish()
                return
            }
            await self.runTurn(request: request, generation: generation, continuation: continuation)
            await self.clearActiveTask(ifMatches: generation)
            continuation.finish()
        }
        activeTask = task
        continuation.onTermination = { _ in
            task.cancel()
        }
        return stream
    }

    // MARK: - Actions - Prompt & Streaming Helpers

    /// Returns only the newly appended suffix from a streaming snapshot without duplicating text.
    static func appendedDelta(previous: String, current: String) -> String {
        guard !current.isEmpty else { return "" }
        if previous.isEmpty { return current }
        guard current.hasPrefix(previous) else { return "" }
        return String(current.dropFirst(previous.count))
    }

    /// Bounds system instructions to preserve room in the 4,096-token on-device context window.
    static func compactInstructions(from request: HarnessRequest, limit: Int = maxInstructionsCharacters) -> String {
        let base =
            SubprocessLifecycle.sanitizedNonEmpty(request.systemPrompt)
            ?? SubprocessLifecycle.sanitizedNonEmpty(request.dynamicContextPrompt)
            ?? defaultInstructions
        return boundedPrefix(base, limit: limit)
    }

    /// Bounds a prompt while keeping its trailing question intact.
    static func compactPrompt(from text: String, limit: Int = maxPromptCharacters) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit, limit > 0 else { return trimmed }
        let marker = "…\n\n"
        guard limit > marker.count else { return String(trimmed.suffix(limit)) }
        let tailLength = limit - marker.count
        let tail = trimmed.suffix(tailLength)
        if let paragraphBreak = tail.range(of: "\n\n") {
            let sliced = tail[paragraphBreak.upperBound...]
            if !sliced.isEmpty {
                return marker + String(sliced)
            }
        }
        return marker + String(tail)
    }

    private static func boundedPrefix(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit, limit > 0 else { return trimmed }
        let suffix = "…"
        guard limit > suffix.count else { return String(trimmed.prefix(limit)) }
        return String(trimmed.prefix(limit - suffix.count)) + suffix
    }

    // MARK: - Mutators

    private func clearActiveTask(ifMatches generation: UInt64) {
        guard turnGeneration == generation else { return }
        activeTask = nil
    }

    private func runTurn(
        request: HarnessRequest,
        generation: UInt64,
        continuation: AsyncStream<HarnessEvent>.Continuation
    ) async {
        switch Self.availability {
        case .available:
            break
        case .unavailable(let reason):
            continuation.yield(.failed(message: reason))
            return
        case .unsupportedOS:
            continuation.yield(.failed(message: Self.unsupportedOSMessage))
            return
        }

        #if canImport(FoundationModels)
            guard #available(macOS 26.0, *) else {
                continuation.yield(.failed(message: Self.unsupportedOSMessage))
                return
            }
            let instructions = Self.compactInstructions(from: request)
            let canPersist = request.persistSession && !request.policyContext.isPrivateSpace
            let initialPrompt = Self.compactPrompt(from: request.prompt)
            let session = acquireSession(
                sessionID: request.sessionID,
                instructions: instructions,
                persist: canPersist
            )

            continuation.yield(.modelResolved(Self.resolvedModelName))
            let firstAttempt = await stream(
                session: session,
                prompt: initialPrompt,
                continuation: continuation
            )
            switch firstAttempt {
            case .completed(let finalText):
                guard turnGeneration == generation else { return }
                continuation.yield(.completed(finalText: finalText))
            case .cancelled(let accumulated):
                if !accumulated.isEmpty {
                    continuation.yield(.completed(finalText: accumulated))
                }
            case .failed(.contextExceeded):
                if canPersist { warmSession = nil }
                let freshSession = LanguageModelSession(instructions: instructions)
                if canPersist, turnGeneration == generation {
                    warmSession = WarmSession(
                        sessionID: request.sessionID,
                        instructions: instructions,
                        box: SessionBox(freshSession)
                    )
                }
                let retryPrompt = Self.compactPrompt(from: request.prompt, limit: Self.retryPromptCharacters)
                let retryAttempt = await stream(
                    session: freshSession,
                    prompt: retryPrompt,
                    continuation: continuation
                )
                switch retryAttempt {
                case .completed(let finalText):
                    guard turnGeneration == generation else { return }
                    continuation.yield(.completed(finalText: finalText))
                case .cancelled(let accumulated):
                    if !accumulated.isEmpty {
                        continuation.yield(.completed(finalText: accumulated))
                    }
                case .failed(.contextExceeded):
                    continuation.yield(.failed(message: Self.contextExceededMessage))
                case .failed(.message(let message)):
                    continuation.yield(.failed(message: message))
                }
            case .failed(.message(let message)):
                continuation.yield(.failed(message: message))
            }
        #else
            continuation.yield(.failed(message: Self.unsupportedOSMessage))
        #endif
    }

    #if canImport(FoundationModels)
        private enum StreamOutcome {
            case completed(String)
            case cancelled(String)
            case failed(TurnErrorClassification)
        }

        @available(macOS 26.0, *)
        private func acquireSession(
            sessionID: UUID,
            instructions: String,
            persist: Bool
        ) -> LanguageModelSession {
            if persist,
                let warmSession,
                warmSession.sessionID == sessionID,
                warmSession.instructions == instructions,
                let existing = warmSession.box.value as? LanguageModelSession
            {
                return existing
            }
            let created = LanguageModelSession(instructions: instructions)
            if persist {
                warmSession = WarmSession(
                    sessionID: sessionID,
                    instructions: instructions,
                    box: SessionBox(created)
                )
            } else {
                warmSession = nil
            }
            return created
        }

        @available(macOS 26.0, *)
        private func stream(
            session: LanguageModelSession,
            prompt: String,
            continuation: AsyncStream<HarnessEvent>.Continuation
        ) async -> StreamOutcome {
            var previousText = ""
            do {
                let responseStream = session.streamResponse(to: prompt)
                for try await snapshot in responseStream {
                    if Task.isCancelled {
                        return .cancelled(previousText)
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
                return .cancelled(previousText)
            } catch {
                if Task.isCancelled {
                    return .cancelled(previousText)
                }
                return .failed(Self.classifyError(error))
            }
        }

        @available(macOS 26.0, *)
        private static func unavailableMessage(
            for reason: SystemLanguageModel.Availability.UnavailableReason
        ) -> String {
            switch reason {
            case .deviceNotEligible:
                return "This Mac doesn’t support on-device Apple Intelligence."
            case .appleIntelligenceNotEnabled:
                return "Turn on Apple Intelligence in System Settings to use on-device Ask."
            case .modelNotReady:
                return assetsUnavailableMessage
            @unknown default:
                return "Apple Intelligence isn’t available on this Mac right now."
            }
        }

        @available(macOS 26.0, *)
        private static func classifyError(_ error: Error) -> TurnErrorClassification {
            if #available(macOS 27.0, *), let lmError = error as? LanguageModelError {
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

        @available(macOS 26.0, *)
        @available(macOS, deprecated: 27.0)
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
