import Foundation
import Observation
@preconcurrency import Translation

/// One live document owns its offer, model work, and restoration token. Nothing
/// here is persisted or shared between pages, Spaces, profiles, or private sessions.
@Observable @MainActor
final class BrowserPageTranslation {
    // MARK: - Static Variables

    /// How many translated texts, or how long, a delivery to the page waits
    /// for before it goes.
    nonisolated private static let deliveryBatchSize = 8
    nonisolated private static let deliveryInterval: Duration = .milliseconds(60)

    // MARK: - Variables

    /// The unsupported-language notice speaks for Detect Language only; a
    /// source the person picks from the menu is one Apple translates.
    var sourceID = "" {
        didSet {
            guard let unsupportedSourceID, sourceID != oldValue else { return }
            let notice = unsupportedNotice(for: unsupportedSourceID)
            if sourceID.isEmpty {
                status = notice
            } else if status == notice {
                status = ""
            }
        }
    }
    var targetID = ""
    private(set) var languages: [Locale.Language] = []
    @ObservationIgnored private var supportedLanguages = BrowserTranslationPreference.Languages.unloaded
    private(set) var installedLanguageIDs: Set<String> = []
    private(set) var downloadRevision = 0
    @ObservationIgnored private var languageCheckID: String?
    @ObservationIgnored private var languageLoadTask: Task<BrowserTranslationPreference.Languages, Never>?

    var downloadedLanguages: [Locale.Language] {
        languages.filter { installedLanguageIDs.contains($0.minimalIdentifier) }
    }
    var otherLanguages: [Locale.Language] { languages.filter { !installedLanguageIDs.contains($0.minimalIdentifier) } }
    var languageStatusID: String { "\(sourceID)|\(targetID)|\(downloadRevision)" }
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var documentRevision = 0
    private(set) var isOffered = false
    private(set) var isDismissed = false
    private(set) var isWorking = false
    private(set) var isTranslated = false
    private(set) var status = ""
    /// The page's language when Apple cannot translate it, which no menu
    /// offers as a source.
    private(set) var unsupportedSourceID: String?
    var showsInformation = false

    @ObservationIgnored private var document: BrowserTranslationDocument?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var activeHostID: UUID?
    @ObservationIgnored private var token: String?
    @ObservationIgnored private var session: TranslationSession?
    @ObservationIgnored private var lastConfiguration: TranslationSession.Configuration?
    @ObservationIgnored private var restorationTask: Task<Void, Error>?
    private var translatedSourceID = ""
    private var translatedTargetID = ""

    var hasSelectedTranslation: Bool {
        isTranslated && sourceID == translatedSourceID && targetID == translatedTargetID
    }

    /// Whether Translate can run: a target is chosen, and the source is one
    /// Apple translates. A page in a language Apple does not translate waits
    /// for the person to choose a source language themselves.
    var canTranslate: Bool {
        !targetID.isEmpty && (unsupportedSourceID == nil || !sourceID.isEmpty)
    }

    var showsToolbar: Bool {
        isOffered && !isDismissed
    }

    var targetName: String { languageName(targetID) }

    func languageName(_ identifier: String) -> String {
        guard !identifier.isEmpty else { return String(localized: "Detect Language") }
        return Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// Apple's low-latency models where they cover the pair, and Apple's
    /// default model for a language they leave out, such as Swedish.
    private func usesLowLatency(from source: String, to target: String) -> Bool {
        supportedLanguages.usesLowLatency(from: source, to: target)
    }

    private func unsupportedNotice(for identifier: String) -> String {
        String(localized: "Apple Translation doesn’t support \(languageName(identifier)).")
    }

    /// Whole-page translation rewrites the live DOM of `document`, the page's
    /// main document on whichever engine shows it.
    func setActive(_ active: Bool, in document: BrowserTranslationDocument, hostID: UUID? = nil) {
        // Reparenting a live page can mount its next host before the previous
        // host disappears. Only the current host may end that presentation.
        if !active, let hostID, activeHostID != hostID { return }
        activeHostID = active ? hostID : nil
        self.document = document
        isActive = active
        if !active { cancel() }
    }

    func loadLanguages() async {
        guard languages.isEmpty else { return }
        let load =
            languageLoadTask
            ?? Task { await BrowserTranslationPreference.languages() }
        languageLoadTask = load
        let loaded = await load.value
        supportedLanguages = loaded
        languages = loaded.all.sorted {
            languageName($0.minimalIdentifier).localizedStandardCompare(languageName($1.minimalIdentifier))
                == .orderedAscending
        }
        languageLoadTask = nil
        guard targetID.isEmpty else { return }
        let preferred = Locale.Language(
            identifier: Locale.preferredLanguages.first ?? TranslationChoice.fallbackPreferredLanguage)
        targetID = BrowserTranslationPreference.preferredTarget(in: languages, preferred: preferred).minimalIdentifier
    }

    func refreshInstalledLanguages(force: Bool = false) async {
        await loadLanguages()
        let check = languageStatusID
        guard force || languageCheckID != check else { return }
        languageCheckID = check
        let identifiers = languages.map(\.minimalIdentifier)
        // Apple reports installed pairs. A positive result confirms both
        // languages; unsupported/supported pairs do not prove either is absent.
        var pairs = identifiers.map { [$0, targetID] }
        if !sourceID.isEmpty { pairs += identifiers.map { [sourceID, $0] } }
        let installed = await Self.installedLanguages(in: pairs, supported: supportedLanguages)
        guard !Task.isCancelled, check == languageStatusID else {
            if languageCheckID == check { languageCheckID = nil }
            return
        }
        installedLanguageIDs = installed
    }

    private nonisolated static func installedLanguages(
        in pairs: [[String]], supported: BrowserTranslationPreference.Languages
    ) async -> Set<String> {
        await withTaskGroup(of: [String].self, returning: Set<String>.self) { group in
            var iterator = pairs.makeIterator()
            func enqueue(_ pair: [String]) {
                group.addTask {
                    guard !Task.isCancelled, !pair[0].isEmpty, !pair[1].isEmpty else { return [] }
                    let lowLatency = supported.usesLowLatency(from: pair[0], to: pair[1])
                    let status = await BrowserTranslationPreference.status(
                        from: .init(identifier: pair[0]), to: .init(identifier: pair[1]), lowLatency: lowLatency)
                    return status == .installed ? pair : []
                }
            }
            for _ in 0..<4 { if let pair = iterator.next() { enqueue(pair) } }
            var installed: Set<String> = []
            for await pair in group {
                installed.formUnion(pair)
                if !Task.isCancelled, let next = iterator.next() { enqueue(next) }
            }
            return installed
        }
    }

    func present() {
        isOffered = true
        isDismissed = false
        Task { await loadLanguages() }
    }

    func setToolbarVisible(_ visible: Bool) {
        guard visible != showsToolbar else { return }
        if visible { present() } else { dismiss() }
    }

    func toggleToolbarVisibility() {
        setToolbarVisible(!showsToolbar)
    }

    func dismiss() {
        isDismissed = true
        // Hiding chrome must not cancel a running page translation.
    }

    func start() {
        guard isActive, !isWorking, canTranslate else { return }
        isOffered = true
        isDismissed = false
        #if targetEnvironment(simulator)
            status = String(
                localized: "Apple Translation requires a physical device. It is not available in Simulator.")
            showsInformation = true
        #else
            isWorking = true
            status = String(localized: "Preparing translation…")
            var next = lastConfiguration ?? .init()
            next.source = sourceID.isEmpty ? nil : .init(identifier: sourceID)
            next.target = .init(identifier: targetID)
            if #available(iOS 26.4, macOS 26.4, *) {
                next.preferredStrategy = usesLowLatency(from: sourceID, to: targetID) ? .lowLatency : .highFidelity
            }
            next.invalidate()
            lastConfiguration = next
            configuration = next
        #endif
    }

    func run(using session: TranslationSession, configuration expected: TranslationSession.Configuration?) async {
        guard expected != nil, expected == configuration, isActive, isWorking, let document else { return }
        self.session = session
        let revision = documentRevision
        let operation = UUID().uuidString
        token = operation
        defer {
            if token == operation {
                isWorking = false
                configuration = nil
                self.session = nil
                downloadRevision &+= 1
            }
        }
        do {
            let capture = try await document.capture(token: operation)
            try validate(operation, revision: revision)
            isTranslated = false
            guard !capture.texts.isEmpty else {
                status = String(
                    localized:
                        "No supported page text was found. Editable fields, embedded pages, and images are excluded.")
                return
            }
            // Only an explicit Translate action reaches the framework's model
            // download consent UI.
            try await session.prepareTranslation()
            try validate(operation, revision: revision)
            var applied = 0
            var completed = 0
            try await Self.translate(capture.texts, using: session) { updates in
                try self.validate(operation, revision: revision)
                applied += try await document.apply(updates, token: operation)
                try self.validate(operation, revision: revision)
                completed += updates.count
                self.isTranslated = applied > 0
                self.status = String(localized: "Translating… \(completed) of \(capture.texts.count)")
            }
            translatedSourceID = sourceID
            translatedTargetID = targetID
            if capture.isLimited || applied < capture.texts.count {
                status = String(
                    localized: "Translated available text. Some content was too large or changed during translation.")
            } else {
                status = String(localized: "Translated to \(targetName)")
            }
        } catch {
            guard token == operation, revision == documentRevision else { return }
            try? await document.restore(token: operation)
            guard token == operation, revision == documentRevision else { return }
            isTranslated = false
            status =
                error is CancellationError
                ? String(localized: "Translation cancelled. Original text restored.")
                : String(localized: "Translation could not finish. \(error.localizedDescription)")
        }
    }

    // Build requests and consume responses away from the UI executor. Repeated
    // text is translated once, and the first result reaches the page immediately.
    private nonisolated static func translate(
        _ texts: [String], using session: TranslationSession,
        receive: @MainActor @Sendable ([BrowserTranslationDocument.Update]) async throws -> Void
    ) async throws {
        let indices = Dictionary(grouping: texts.indices, by: { texts[$0] })
        var seen: Set<String> = []
        let requests = texts.enumerated().compactMap { index, text -> TranslationSession.Request? in
            guard seen.insert(text).inserted else { return nil }
            return TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
        }
        var pending: [BrowserTranslationDocument.Update] = []
        var lastDelivery: ContinuousClock.Instant?
        for try await response in session.translate(batch: requests) {
            try Task.checkCancellation()
            guard let identifier = response.clientIdentifier, let index = Int(identifier), texts.indices.contains(index)
            else { continue }
            pending += (indices[texts[index]] ?? []).map { .init(index: $0, text: response.targetText) }
            let now = ContinuousClock.now
            if lastDelivery == nil || pending.count >= Self.deliveryBatchSize
                || lastDelivery!.duration(to: now) >= Self.deliveryInterval
            {
                try await receive(pending)
                pending.removeAll(keepingCapacity: true)
                lastDelivery = now
            }
        }
        if !pending.isEmpty { try await receive(pending) }
    }

    private func validate(_ operation: String, revision: Int) throws {
        try Task.checkCancellation()
        guard isActive, token == operation, documentRevision == revision else { throw CancellationError() }
    }

    func suspend() {
        activeHostID = nil
        isActive = false
        cancel()
    }

    func showOriginal() {
        cancel(restoringCompleted: true)
    }

    func cancel(restoringCompleted: Bool = false) {
        guard isWorking || restoringCompleted else { return }
        // Before macOS 26 a session can't be stopped; the cleared token
        // drops whatever it still returns.
        if #available(macOS 26, *) { session?.cancel() }
        session = nil
        configuration = nil
        isWorking = false
        let previous = token
        token = nil
        isTranslated = false
        status = String(localized: "Original page")
        if let previous, let document {
            let revision = documentRevision
            let restoration = Task { try await document.restore(token: previous) }
            restorationTask = restoration
            Task {
                do { try await restoration.value } catch {
                    guard token == nil, revision == documentRevision else { return }
                    status = String(localized: "The page could not be restored. Reload to show the original document.")
                }
            }
        }
    }

    func prepareForReaderMode() async throws {
        reset()
        try await restorationTask?.value
    }

    func documentURLDidChange(from previous: URL?, to next: URL?) {
        // In-document anchors retain their translation; a new route does not.
        guard
            previous?.absoluteString.split(separator: "#", maxSplits: 1).first
                != next?.absoluteString.split(separator: "#", maxSplits: 1).first
        else { return }
        reset()
    }

    func reset() {
        cancel(restoringCompleted: true)
        documentRevision &+= 1
        sourceID = ""
        unsupportedSourceID = nil
        isOffered = false
        isDismissed = false
        showsInformation = false
        status = ""
    }
}
