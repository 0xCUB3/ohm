import Foundation
@preconcurrency import Translation

/// What turns a page's passages into the reader's language: Apple's session, or
/// a stand-in for one.
@MainActor
protocol BrowserPageTranslator {
    /// Gets the models ready, for which the system may ask to download them.
    func prepare() async throws
    /// Hands `receive` each passage translated, in any order.
    func translate(
        _ passages: [BrowserTranslationDocument.Passage],
        receive: @escaping @MainActor @Sendable ([BrowserTranslationDocument.Update]) async throws -> Void
    ) async throws
    func cancel()
}

/// Apple's on-device translation.
struct BrowserSystemTranslator: BrowserPageTranslator {
    // MARK: - Variables

    let session: TranslationSession

    // MARK: - Actions

    func prepare() async throws { try await session.prepareTranslation() }

    func cancel() {
        // Before macOS 26 a session can't be stopped; whatever it still
        // returns is dropped.
        if #available(macOS 26, *) { session.cancel() }
    }

    func translate(
        _ passages: [BrowserTranslationDocument.Passage],
        receive: @escaping @MainActor @Sendable ([BrowserTranslationDocument.Update]) async throws -> Void
    ) async throws {
        // Most passages are one piece, and Apple is fastest with those together.
        try await Self.translateTogether(passages.filter { $0.pieces.count == 1 }, using: session, receive: receive)
        for passage in passages where passage.pieces.count > 1 {
            try Task.checkCancellation()
            let runs =
                if #available(iOS 26.4, macOS 26.4, *) {
                    try await Self.translateWhole(passage, using: session)
                } else {
                    try await Self.translateInPieces(passage, using: session)
                }
            guard runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) else { continue }
            try await receive([.init(index: passage.index, runs: runs)])
        }
    }

    private nonisolated static func translateTogether(
        _ passages: [BrowserTranslationDocument.Passage], using session: TranslationSession,
        receive: @MainActor @Sendable ([BrowserTranslationDocument.Update]) async throws -> Void
    ) async throws {
        guard !passages.isEmpty else { return }
        let requests = passages.enumerated().map {
            TranslationSession.Request(sourceText: $0.element.pieces[0].text, clientIdentifier: String($0.offset))
        }
        for try await response in session.translate(batch: requests) {
            try Task.checkCancellation()
            guard let place = response.clientIdentifier.flatMap(Int.init), passages.indices.contains(place),
                !response.targetText.allSatisfy(\.isWhitespace)
            else { continue }
            try await receive([
                .init(index: passages[place].index, runs: [.init(piece: 0, text: response.targetText)])
            ])
        }
    }

    /// Translates a passage as one text with its pieces marked, so a sentence
    /// reads as one although links and styles split it. Apple keeps the marks
    /// only for a text asked for by itself, not for one of a batch.
    @available(iOS 26.4, macOS 26.4, *)
    private nonisolated static func translateWhole(
        _ passage: BrowserTranslationDocument.Passage, using session: TranslationSession
    ) async throws -> [BrowserTranslationDocument.Update.Run] {
        var source = AttributedString()
        for (index, piece) in passage.pieces.enumerated() {
            var part = AttributedString(piece.text)
            part[PassagePiece.self] = index
            if piece.isKept { part.translation.skipsTranslation = true }
            source += part
        }
        let response = try await session.translate(source)
        guard let text = response.attributedTargetText else { return [.init(piece: nil, text: response.targetText)] }
        return text.runs[PassagePiece.self].map { .init(piece: $0, text: String(text[$1].characters)) }
    }

    /// Before 26.4 Apple translates plain text only, which can't say where a
    /// passage's pieces went, so each goes by itself.
    private nonisolated static func translateInPieces(
        _ passage: BrowserTranslationDocument.Passage, using session: TranslationSession
    ) async throws -> [BrowserTranslationDocument.Update.Run] {
        var texts = passage.pieces.map(\.text)
        let requests = passage.pieces.enumerated().compactMap { index, piece in
            piece.isKept || !piece.text.contains(where: \.isLetter)
                ? nil : TranslationSession.Request(sourceText: piece.text, clientIdentifier: String(index))
        }
        for response in try await session.translations(from: requests) {
            guard let index = response.clientIdentifier.flatMap(Int.init), texts.indices.contains(index) else {
                continue
            }
            let source = texts[index]
            let leading = source.prefix(while: \.isWhitespace)
            let trailing =
                source.lastIndex(where: { !$0.isWhitespace })
                .map { source[source.index(after: $0)...] } ?? ""
            texts[index] = leading + response.targetText.trimmingCharacters(in: .whitespaces) + trailing
        }
        return texts.enumerated().map { .init(piece: $0.offset, text: $0.element) }
    }
}

/// Marks which of a passage's pieces words come from, through a translation.
private enum PassagePiece: AttributedStringKey {
    typealias Value = Int

    static let name = "ohm.passagePiece"
}
