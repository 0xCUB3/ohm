import Foundation
import Observation

// MARK: - Types

enum BrowserReaderModeAction: String, CaseIterable, Sendable {
    case availability
    case activate
    case style
    case deactivate
    case snapshot
}

/// The colors Reader draws an article in. Reader's script owns the colors each name stands for.
struct BrowserReaderTheme: Hashable, Sendable {
    // MARK: - Static Variables

    static let auto = Self(name: "auto", title: "Auto", symbol: "circle.lefthalf.filled")
    static let white = Self(name: "white", title: "White", symbol: "sun.max")
    static let sepia = Self(name: "sepia", title: "Sepia", symbol: "book")
    static let gray = Self(name: "gray", title: "Gray", symbol: "moon")
    static let black = Self(name: "black", title: "Black", symbol: "moon.fill")
    static let all = [auto, white, sepia, gray, black]

    // MARK: - Variables

    /// The persisted spelling, which Reader's script knows the theme by.
    let name: String
    let title: LocalizedStringResource
    let symbol: String

    // MARK: - Initializers

    private init(name: String, title: LocalizedStringResource, symbol: String) {
        self.name = name
        self.title = title
        self.symbol = symbol
    }

    // MARK: - Actions - Lookup

    static func named(_ name: String?) -> Self? { all.first { $0.name == name } }

    // MARK: - Actions - Identity

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

/// The typeface Reader sets an article's text in.
struct BrowserReaderFont: Hashable, Sendable {
    // MARK: - Static Variables

    static let serif = Self(name: "serif", title: "Serif", symbol: "textformat")
    static let sans = Self(name: "sans", title: "Sans", symbol: "textformat.alt")
    static let all = [serif, sans]

    // MARK: - Variables

    /// The persisted spelling, which Reader's script knows the typeface by.
    let name: String
    let title: LocalizedStringResource
    let symbol: String

    // MARK: - Initializers

    private init(name: String, title: LocalizedStringResource, symbol: String) {
        self.name = name
        self.title = title
        self.symbol = symbol
    }

    // MARK: - Actions - Lookup

    static func named(_ name: String?) -> Self? { all.first { $0.name == name } }

    // MARK: - Actions - Identity

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
    func hash(into hasher: inout Hasher) { hasher.combine(name) }
}

/// How large Reader sets an article's text, in steps from its own size.
struct BrowserReaderTextSize: Hashable, Sendable {
    // MARK: - Static Variables

    static let standard = Self(step: 0)
    private static let steps = -3...6
    private static let growth = 1.1

    // MARK: - Variables

    let step: Int
    var scale: Double { pow(Self.growth, Double(step)) }
    var smaller: Self { Self(step: step - 1) }
    var larger: Self { Self(step: step + 1) }

    // MARK: - Initializers

    /// The size `step` steps from Reader's own, or the nearest there is.
    init(step: Int) {
        self.step = min(max(step, Self.steps.lowerBound), Self.steps.upperBound)
    }
}

/// How Reader looks on this device.
struct BrowserReaderAppearance: Hashable, Sendable {
    // MARK: - Variables

    var theme = BrowserReaderTheme.auto
    var font = BrowserReaderFont.serif
    var textSize = BrowserReaderTextSize.standard

    /// What Reader's script takes as `readerModeStyle`.
    var scriptArgument: [String: Any] { ["theme": theme.name, "font": font.name, "scale": textSize.scale] }
}

/// Engine-neutral Reader Mode bridge over any page whose main document can
/// evaluate Ohm's core-owned Reader Mode script (WebKit or Chromium).
@MainActor
final class BrowserContentReaderModeDocument: BrowserReaderModeDocument {
    // MARK: - Types

    /// Runs `body` as the body of an async function with `arguments` bound as
    /// constants in the page's main document.
    typealias Evaluate = @MainActor (_ body: String, _ arguments: [String: Any]) async throws -> Any?

    // MARK: - Variables

    private let documentURL: @MainActor () -> URL?
    private let translation: BrowserPageTranslation
    private let evaluate: Evaluate
    private var followsAppearance = false

    var url: URL? { documentURL() }

    // MARK: - Initializers

    init(
        url: @escaping @MainActor () -> URL?,
        translation: BrowserPageTranslation,
        evaluate: @escaping Evaluate
    ) {
        documentURL = url
        self.translation = translation
        self.evaluate = evaluate
    }

    /// The main document of a page whose engine runs Ohm's content scripting
    /// itself (such as Chromium).
    convenience init(
        mainFrameOf scripting: any BrowserPageContentScripting,
        url: @escaping @MainActor () -> URL?,
        translation: BrowserPageTranslation
    ) {
        self.init(url: url, translation: translation) { [weak scripting] body, arguments in
            try await scripting?.callAsyncJavaScriptInMainFrame(body, arguments: arguments)
        }
    }

    // MARK: - Actions - Reader Mode

    func prepareForReaderMode() async throws {
        try await translation.prepareForReaderMode()
    }

    func readerModeIsAvailable() async throws -> Bool {
        try await Self.isAvailable(evaluate: evaluate)
    }

    func activateReaderMode() async throws {
        followAppearance()
        try await Self.activate(evaluate: evaluate)
    }

    func deactivateReaderMode() async throws {
        try await Self.deactivate(evaluate: evaluate)
    }

    /// Restyles the article whenever the person changes how Reader looks, from any window. The script leaves a page
    /// that shows no article as it is.
    private func followAppearance() {
        guard !followsAppearance else { return }
        followsAppearance = true
        withObservationTracking {
            _ = BrowserDeviceAppearanceStore.shared.readerAppearance
        } onChange: { [weak self] in
            Task { @MainActor in await self?.appearanceDidChange() }
        }
    }

    private func appearanceDidChange() async {
        followsAppearance = false
        followAppearance()
        let appearance = BrowserDeviceAppearanceStore.shared.readerAppearance
        _ = try? await Self.apply(appearance, evaluate: evaluate)
    }

    static func isAvailable(evaluate: Evaluate) async throws -> Bool {
        try await perform(.availability, evaluate: evaluate) as? Bool == true
    }

    static func activate(evaluate: Evaluate) async throws {
        guard try await perform(.activate, evaluate: evaluate) as? Bool == true else {
            throw BrowserReaderModeError.articleUnavailable
        }
    }

    /// Styles the article the page shows, and answers whether it shows one.
    static func apply(_ appearance: BrowserReaderAppearance, evaluate: Evaluate) async throws -> Bool {
        try await perform(.style, appearance: appearance, evaluate: evaluate) as? Bool == true
    }

    static func deactivate(evaluate: Evaluate) async throws {
        guard try await perform(.deactivate, evaluate: evaluate) as? Bool == true else {
            throw BrowserReaderModeError.presentationFailed
        }
    }

    static func snapshot(evaluate: Evaluate) async throws -> BrowserReaderModeSnapshot {
        try BrowserReaderModeSnapshotDecoder.decode(
            try await perform(.snapshot, evaluate: evaluate)
        )
    }

    private static func perform(
        _ action: BrowserReaderModeAction,
        appearance: BrowserReaderAppearance = BrowserDeviceAppearanceStore.shared.readerAppearance,
        evaluate: Evaluate
    ) async throws -> Any? {
        try await evaluate(
            BrowserReaderModeJavaScriptBridge.source,
            [
                "action": action.rawValue,
                "readerModeLabel": String(localized: "Reader Mode"),
                "readerModePrintLayout": true,
                "readerModeStyle": appearance.scriptArgument,
            ]
        )
    }
}
