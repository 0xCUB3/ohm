import Foundation

/// The page's main document as whole-page translation reads and rewrites it:
/// Ohm's translation bridge, run in an isolated world the page cannot see
/// through whichever engine shows the page. The page's engine adapter supplies
/// it, with the engine's own way to evaluate that bridge.
@MainActor
struct BrowserTranslationDocument {
    // MARK: - Types

    /// Runs `body` as the body of an async function with `arguments` bound as
    /// constants, in the main document's translation world, and answers its
    /// result, or nil when the document is gone.
    typealias Evaluate = @MainActor (_ body: String, _ arguments: [String: Any]) async throws -> Any?

    /// Words from the page, and the language the page says it is in.
    nonisolated struct Sample: Sendable {
        let text: String
        let declaredLanguage: String
    }

    /// What reads as one on the page, a paragraph or a heading, in the pieces
    /// its links and styles split it into.
    struct Passage: Equatable, Sendable {
        struct Piece: Equatable, Sendable {
            let text: String
            /// Stays as it is, like code in a sentence.
            let isKept: Bool
        }

        let index: Int
        let pieces: [Piece]
    }

    /// The passages to translate next, nearest to the reader first.
    struct Batch {
        let passages: [Passage]
        /// How many the page has in all.
        let total: Int
    }

    /// A passage translated, in the order it now reads.
    struct Update: Equatable, Sendable {
        struct Run: Equatable, Sendable {
            /// The piece these words come from, or nil for ones the
            /// translation added.
            let piece: Int?
            let text: String
        }

        let index: Int
        let runs: [Run]
    }

    // MARK: - Variables

    private let evaluate: Evaluate

    // MARK: - Initializers

    init(evaluate: @escaping Evaluate) {
        self.evaluate = evaluate
    }

    /// The main document of a page whose engine runs Ohm's content bridges
    /// itself.
    init(mainFrameOf scripting: any BrowserPageContentScripting) {
        evaluate = { [weak scripting] body, arguments in
            try await scripting?.callAsyncJavaScriptInMainFrame(body, arguments: arguments)
        }
    }

    // MARK: - Actions - Document

    func sample() async throws -> Sample {
        let value = try await perform("sample") as? [String: Any]
        return Sample(text: value?["text"] as? String ?? "", declaredLanguage: value?["language"] as? String ?? "")
    }

    /// Takes up the page's words under `token`, and answers whether it has any
    /// to give.
    func begin(token: String) async throws -> Bool {
        try await perform("begin", token: token) as? Bool == true
    }

    /// The next passages without a translation, or nil once `token` ended.
    func next(_ limit: Int, token: String) async throws -> Batch? {
        try await (perform("next", token: token, ["limit": limit]) as? [String: Any]).map(Batch.init)
    }

    /// Waits until the page gains something, and answers false once there is
    /// nothing to wait for: the translation ended, or its waiter was let go.
    func waitForAdditions(token: String) async throws -> Bool {
        try await withTaskCancellationHandler {
            try await perform("wait", token: token) as? Bool == true
        } onCancel: {
            // A script's promise doesn't hear of the cancellation by itself.
            Task { @MainActor in _ = try? await perform("release", token: token) }
        }
    }

    /// Puts translated passages in the page, and answers how many places took one.
    @discardableResult
    func apply(_ updates: [Update], token: String) async throws -> Int {
        let values = updates.map { update in
            [
                "index": update.index, "pieces": update.runs.map { $0.piece ?? -1 }, "texts": update.runs.map(\.text),
            ] as [String: Any]
        }
        return try await perform("apply", token: token, ["updates": values]) as? Int ?? 0
    }

    func restore(token: String) async throws {
        _ = try await perform("restore", token: token)
    }

    private func perform(_ action: String, token: String = "", _ values: [String: Any] = [:]) async throws -> Any? {
        let arguments: [String: Any] = ["action": action, "token": token, "limit": 0, "updates": [Any]()]
        return try await evaluate(BrowserTranslationJavaScript.source, arguments.merging(values) { $1 })
    }
}

extension BrowserTranslationDocument.Batch {
    fileprivate init(_ value: [String: Any]) {
        total = (value["total"] as? NSNumber)?.intValue ?? 0
        passages = (value["passages"] as? [[String: Any]] ?? []).compactMap { passage in
            guard let index = (passage["index"] as? NSNumber)?.intValue, let texts = passage["texts"] as? [String],
                let kept = passage["kept"] as? [Bool]
            else { return nil }
            return .init(index: index, pieces: zip(texts, kept).map { .init(text: $0, isKept: $1) })
        }
    }
}
