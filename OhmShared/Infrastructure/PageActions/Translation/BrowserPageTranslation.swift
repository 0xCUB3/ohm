import Foundation
import Observation
@preconcurrency import Translation

/// Translating one page: whether its language is one the person doesn't read,
/// the translation while it runs and after, and the way back to the original.
/// Nothing here is persisted or shared between pages, Spaces, profiles, or
/// private sessions, and the words never leave the device.
@Observable @MainActor
final class BrowserPageTranslation {
    // MARK: - Types

    enum Phase: Equatable {
        /// Nothing is known of the page, or it is in a language the person reads.
        case none
        /// The page is in another language, which Apple translates.
        case offered
        /// The page is in another language, which Apple doesn't translate.
        case unavailable
        /// `completed` of `total` passages are done, none known while the models get ready.
        case translating(completed: Int, total: Int)
        case translated
    }

    /// Why a translation didn't happen, for the person who asked for it.
    struct Problem: Equatable {
        let id = UUID()
        let message: String
    }

    typealias SupportCheck =
        @MainActor (_ source: String, _ target: String) async -> BrowserTranslationPreference.Support

    // MARK: - Static Variables

    /// How long a page that changed its address without loading gets to show
    /// what it went to.
    private static let routeSettling: Duration = .milliseconds(1500)
    /// How many passages go to the models at once. Few, so what the reader
    /// scrolls to is soon next.
    private static let batchSize = 16

    // MARK: - Variables

    private(set) var phase = Phase.none
    /// The page's language and the one it is translated to, as identifiers.
    private(set) var sourceID = ""
    private(set) var targetID = ""
    private(set) var problem: Problem?
    /// Starts Apple's session in the view that shows the page.
    private(set) var configuration: TranslationSession.Configuration?

    @ObservationIgnored private let preferredLanguages: () -> [String]
    @ObservationIgnored private let support: SupportCheck
    @ObservationIgnored private var document: BrowserTranslationDocument?
    /// Counts the documents this page has shown, so work for one never
    /// touches the next.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var translator: (any BrowserPageTranslator)?
    /// The run that has `translator`.
    @ObservationIgnored private var runID: UUID?
    @ObservationIgnored private var restoration: Task<Void, Error>?
    @ObservationIgnored private var lookAgain: Task<Void, Never>?

    var isWorking: Bool {
        if case .translating = phase { return true }
        return false
    }

    /// Whether a page in another language shows, which its menus then name.
    var isOffered: Bool { phase != .none }

    /// How much is done, or nil while that isn't known.
    var progress: Double? {
        guard case .translating(let completed, let total) = phase, total > 0 else { return nil }
        return Double(completed) / Double(total)
    }

    var sourceName: String { Self.name(of: sourceID) }
    var targetName: String { Self.name(of: targetID) }

    /// What the page's menus and its shortcut do now.
    var actionTitle: LocalizedStringResource {
        switch phase {
        case .none, .offered, .unavailable: targetID.isEmpty ? "Translate Page" : "Translate to \(targetName)"
        case .translating: "Stop Translating"
        case .translated: "View Original"
        }
    }

    // MARK: - Initializers

    init(
        preferredLanguages: @escaping () -> [String] = { Locale.preferredLanguages },
        support: @escaping SupportCheck = BrowserTranslationPreference.support
    ) {
        self.preferredLanguages = preferredLanguages
        self.support = support
    }

    // MARK: - Actions - Offering

    /// Finds out what language the page in `document` is in once it has
    /// loaded, and offers to translate one the person doesn't read.
    func look(at document: BrowserTranslationDocument?) async {
        guard let document, phase == .none else { return }
        self.document = document
        let revision = revision
        guard let sample = try? await document.sample(), let source = await BrowserPageLanguage.identifier(of: sample),
            revision == self.revision, phase == .none
        else { return }
        let preferred = preferredLanguages()
        guard !BrowserTranslationPreference.reads(source, preferred: preferred) else { return }
        // Most people's first language is one Apple has; where it isn't, the
        // next they read may be.
        var target = preferred.first ?? TranslationChoice.fallbackPreferredLanguage
        var isAvailable = false
        for language in preferred.isEmpty ? [target] : preferred {
            guard await support(source, language) != .unsupported else { continue }
            target = language
            isAvailable = true
            break
        }
        guard revision == self.revision, phase == .none else { return }
        offer(from: source, to: target, in: document, isAvailable: isAvailable)
    }

    /// Offers the page in `document`, which is in `source`, in `target`.
    func offer(
        from source: String, to target: String, in document: BrowserTranslationDocument, isAvailable: Bool = true
    ) {
        self.document = document
        sourceID = source
        targetID = target
        phase = isAvailable ? .offered : .unavailable
    }

    /// Translates the page, stops doing so, or brings the original back,
    /// whichever `actionTitle` says.
    func act() {
        switch phase {
        case .none: break
        case .unavailable: report(Self.unavailableMessage(from: sourceName, to: targetName))
        case .offered: Task { await start() }
        case .translating, .translated: showOriginal()
        }
    }

    // MARK: - Actions - Translating

    /// Has the view that shows the page begin a session with Apple's models.
    func start() async {
        guard phase == .offered else { return }
        phase = .translating(completed: 0, total: 0)
        let revision = revision
        let support = await support(sourceID, targetID)
        guard revision == self.revision, isWorking else { return }
        var next = TranslationSession.Configuration(
            source: .init(identifier: sourceID), target: .init(identifier: targetID))
        if #available(iOS 26.4, macOS 26.4, *) {
            let isFast =
                switch support {
                case .installed(let isFast), .downloadable(let isFast): isFast
                case .unsupported: false
                }
            next.preferredStrategy = isFast ? .lowLatency : .highFidelity
        }
        configuration = next
    }

    /// Translates with `translator` for as long as the page shows: what it
    /// has, then what it gains. The view that shows the page calls this, and
    /// again when the page comes back on screen.
    func run(using translator: any BrowserPageTranslator) async {
        guard isWorking || phase == .translated, self.translator == nil, let document else { return }
        let runID = UUID()
        self.runID = runID
        self.translator = translator
        let revision = revision
        defer { if self.runID == runID { self.translator = nil } }
        do {
            if isWorking {
                let token = UUID().uuidString
                self.token = token
                // Only the person's own Translate gets here, so this is where
                // the system may ask to download the models.
                try await translator.prepare()
                guard try await document.begin(token: token) else { throw TranslationError.nothingToTranslate }
            }
            guard let token else { return }
            repeat {
                try await translate(document, under: token, using: translator)
                if isWorking { phase = .translated }
            } while try await document.waitForAdditions(token: token)
        } catch {
            guard self.runID == runID, revision == self.revision, isWorking else { return }
            end()
            if !(error is CancellationError) { report(message(for: error)) }
        }
    }

    /// Translates everything `document` has without a translation.
    private func translate(
        _ document: BrowserTranslationDocument, under token: String, using translator: any BrowserPageTranslator
    ) async throws {
        while true {
            let batch = try await document.next(Self.batchSize, token: token)
            try check(token)
            guard let batch else { throw CancellationError() }
            guard !batch.passages.isEmpty else { return }
            advance(by: 0, of: batch.total)
            try await translator.translate(batch.passages) { updates in
                try self.check(token)
                try await document.apply(updates, token: token)
                self.advance(by: updates.count)
            }
        }
    }

    /// Throws once the translation under `token` ended.
    private func check(_ token: String) throws {
        try Task.checkCancellation()
        guard self.token == token else { throw CancellationError() }
    }

    private func advance(by completed: Int, of total: Int? = nil) {
        guard case .translating(let done, let all) = phase else { return }
        phase = .translating(completed: done + completed, total: total ?? all)
    }

    // MARK: - Actions - The original

    /// Stops translating, or takes the translation back.
    func showOriginal() {
        guard isWorking || phase == .translated else { return }
        end()
    }

    /// The page left the screen. A translation under way ends, since its
    /// session goes with the view, and one that is done stays.
    func suspend() {
        if isWorking { end() }
    }

    /// Puts the page's own words back and offers the translation again.
    private func end() {
        translator?.cancel()
        translator = nil
        runID = nil
        configuration = nil
        phase = .offered
        guard let token, let document else { return }
        self.token = nil
        restoration = Task { try await document.restore(token: token) }
    }

    func prepareForReaderMode() async throws {
        showOriginal()
        try await restoration?.value
    }

    // MARK: - Actions - Navigation

    func documentURLDidChange(from previous: URL?, to next: URL?) {
        // In-document anchors retain their translation; a new route does not.
        guard Self.withoutFragment(previous) != Self.withoutFragment(next) else { return }
        let document = document
        reset()
        // A page that goes somewhere without loading has nobody else to say so.
        lookAgain = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.routeSettling)) != nil else { return }
            await self?.look(at: document)
        }
    }

    private static func withoutFragment(_ url: URL?) -> Substring? {
        guard let string = url?.absoluteString else { return nil }
        return string[..<(string.firstIndex(of: "#") ?? string.endIndex)]
    }

    /// Forgets the document, which another is about to replace.
    func reset() {
        lookAgain?.cancel()
        showOriginal()
        revision &+= 1
        phase = .none
        sourceID = ""
        targetID = ""
        problem = nil
    }

    // MARK: - Actions - Words

    private func report(_ message: String) { problem = Problem(message: message) }

    private func message(for error: any Error) -> String {
        switch error {
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
            TranslationError.unsupportedLanguagePairing:
            return Self.unavailableMessage(from: sourceName, to: targetName)
        case TranslationError.nothingToTranslate:
            return String(localized: "This page has no text to translate.")
        default:
            if #available(iOS 26, macOS 26, *), case TranslationError.notInstalled = error {
                return String(localized: "\(sourceName) isn’t downloaded yet.")
            }
            return String(localized: "This page couldn’t be translated.")
        }
    }

    private static func unavailableMessage(from source: String, to target: String) -> String {
        #if targetEnvironment(simulator)
            // Simulator has none of Apple's models and says so of every pair.
            String(localized: "Simulator can’t translate pages.")
        #else
            String(localized: "Apple can’t translate \(source) to \(target).")
        #endif
    }

    /// The language as the person calls it, without its region, and with its
    /// script only where the identifier says one, as for Chinese.
    private static func name(of identifier: String) -> String {
        let language = Locale.Language.Components(identifier: identifier)
        let name = [language.languageCode?.identifier, language.script?.identifier].compactMap(\.self).joined(
            separator: "-")
        return Locale.current.localizedString(forIdentifier: name) ?? identifier
    }
}
