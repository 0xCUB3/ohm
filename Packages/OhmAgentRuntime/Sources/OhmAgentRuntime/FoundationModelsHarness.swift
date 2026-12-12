import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device Apple FoundationModels harness (`#if canImport(FoundationModels)`).
/// Emits incremental deltas when available on macOS 26.0+, or a deterministic fallback/error otherwise.
public actor FoundationModelsHarness: HarnessTransport {
    public nonisolated let kind: HarnessKind = .foundationModels
    private var activeTask: Task<Void, Never>?
    private let unavailableFallback: (@Sendable (HarnessRequest) -> String)?

    public init(unavailableFallback: (@Sendable (HarnessRequest) -> String)? = nil) {
        self.unavailableFallback = unavailableFallback
    }

    public static var isSystemModelAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Why the system model can't run, as a clause for the failure message (empty when there's nothing to add).
    public static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), case .unavailable(let reason) = SystemLanguageModel.default.availability {
            switch reason {
            case .appleIntelligenceNotEnabled: return ": turn on Apple Intelligence in System Settings"
            case .modelNotReady: return ": the on-device model is still downloading"
            case .deviceNotEligible: return ": this Mac doesn't support Apple Intelligence"
            @unknown default: return ""
            }
        }
        #endif
        return " on this system"
    }

    public func start(request: HarnessRequest) async -> AsyncStream<HarnessEvent> {
        await stop()
        let fallback = unavailableFallback
        return AsyncStream { continuation in
            let task = Task {
                #if canImport(FoundationModels)
                if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
                    do {
                        continuation.yield(.modelResolved("apple-intelligence"))
                        let boundedInstructions = request.systemPrompt.map { prompt in
                            prompt.count > 6000 ? String(prompt.prefix(6000)) : prompt
                        }
                        let session = LanguageModelSession(
                            model: .default,
                            instructions: boundedInstructions
                        )
                        var emitted = ""
                        let stream = session.streamResponse(to: request.prompt)
                        for try await snapshot in stream {
                            if Task.isCancelled { break }
                            let current = snapshot.content
                            if current.hasPrefix(emitted) {
                                let delta = String(current.dropFirst(emitted.count))
                                if !delta.isEmpty {
                                    continuation.yield(.textDelta(delta))
                                }
                            } else if !current.isEmpty {
                                continuation.yield(.textDelta(current))
                            }
                            emitted = current
                        }
                        if !Task.isCancelled {
                            continuation.yield(.completed(finalText: emitted))
                        }
                        continuation.finish()
                        return
                    } catch let error as LanguageModelSession.GenerationError {
                        if case .exceededContextWindowSize = error {
                            continuation.yield(.failed(message: "The prompt and page context exceed the on-device model's context window. Shorten the request or switch to another harness."))
                        } else {
                            continuation.yield(.failed(message: "FoundationModels error: \(error.localizedDescription)"))
                        }
                        continuation.finish()
                        return
                    } catch {
                        continuation.yield(.failed(message: "FoundationModels error: \(error.localizedDescription)"))
                        continuation.finish()
                        return
                    }
                }
                #endif

                if let fallback {
                    let text = fallback(request)
                    if !text.isEmpty {
                        continuation.yield(.textDelta(text))
                    }
                    continuation.yield(.completed(finalText: text))
                } else {
                    continuation.yield(.failed(message: "Apple FoundationModels is unavailable\(Self.unavailableReason)."))
                }
                continuation.finish()
            }
            self.activeTask = task
        }
    }

    public func stop() async {
        activeTask?.cancel()
        activeTask = nil
    }
}
