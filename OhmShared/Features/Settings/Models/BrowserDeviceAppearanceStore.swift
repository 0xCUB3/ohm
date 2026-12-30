import Foundation
import Observation
import SwiftUI

/// Default mode the center Command Bar opens in when invoked via `⌘K` / `⌘T`.
enum OrbitCommandBarMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case search
    case ask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: String(localized: "Search")
        case .ask: String(localized: "Ask")
        }
    }

    var toggled: Self {
        self == .search ? .ask : .search
    }
}

/// Minimal device appearance store for Orbit: system/light/dark color scheme,
/// sidebar side preference, default command bar mode, Reader's look, app icon, and Picture-in-Picture frame metrics.
@MainActor
@Observable
final class BrowserDeviceAppearanceStore {
    struct PictureInPictureAppearance: Equatable, Sendable {
        let borderWidth: CGFloat
        let cornerRadius: CGFloat

        var videoCornerRadius: CGFloat { max(0, cornerRadius - borderWidth) }
    }

    static let shared = BrowserDeviceAppearanceStore()
    static let modeKey = "ohm.appearance.mode"
    static let sidebarOnRightKey = "ohm.appearance.sidebarOnRight"
    static let defaultCommandBarModeKey = "ohm.commandBar.defaultMode"
    static let readerThemeKey = "ohm.reader.theme"
    static let readerFontKey = "ohm.reader.font"
    static let readerTextSizeKey = "ohm.reader.textSize"

    @ObservationIgnored private let defaults: UserDefaults

    var mode: BrowserAppearanceMode {
        didSet { defaults.set(mode.name, forKey: Self.modeKey) }
    }

    var sidebarOnRight: Bool {
        didSet { defaults.set(sidebarOnRight, forKey: Self.sidebarOnRightKey) }
    }

    var defaultCommandBarMode: OrbitCommandBarMode {
        didSet { defaults.set(defaultCommandBarMode.rawValue, forKey: Self.defaultCommandBarModeKey) }
    }

    /// How Reader looks on this device, in every page that shows it.
    var readerAppearance: BrowserReaderAppearance {
        didSet {
            defaults.set(readerAppearance.theme.name, forKey: Self.readerThemeKey)
            defaults.set(readerAppearance.font.name, forKey: Self.readerFontKey)
            defaults.set(readerAppearance.textSize.step, forKey: Self.readerTextSizeKey)
        }
    }

    /// What the tab of the app's icon lies on. iOS keeps the choice itself.
    var iconBackground: OhmIconBackground {
        didSet {
            #if os(iOS)
                let name = iconBackground == .ember ? nil : iconBackground.name
                guard name != UIApplication.shared.alternateIconName else { return }
                UIApplication.shared.setAlternateIconName(name) { [weak self] error in
                    guard error != nil else { return }
                    Task { @MainActor in self?.iconBackground = .named(UIApplication.shared.alternateIconName) }
                }
            #else
                defaults.set(iconBackground.name, forKey: OhmIconBackground.preferenceKey)
            #endif
        }
    }

    var shownColorScheme: ColorScheme = .light

    var colorScheme: ColorScheme? { mode.colorScheme }
    var pictureInPictureAppearance: PictureInPictureAppearance {
        PictureInPictureAppearance(borderWidth: 1, cornerRadius: 12)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.mode = BrowserAppearanceMode.named(defaults.string(forKey: Self.modeKey)) ?? .standard
        self.sidebarOnRight = defaults.bool(forKey: Self.sidebarOnRightKey)
        self.defaultCommandBarMode =
            defaults.string(forKey: Self.defaultCommandBarModeKey).flatMap(OrbitCommandBarMode.init(rawValue:))
            ?? .search
        self.readerAppearance = BrowserReaderAppearance(
            theme: .named(defaults.string(forKey: Self.readerThemeKey)) ?? .auto,
            font: .named(defaults.string(forKey: Self.readerFontKey)) ?? .serif,
            textSize: BrowserReaderTextSize(step: defaults.integer(forKey: Self.readerTextSizeKey)))
        #if os(iOS)
            let icon = UIApplication.shared.alternateIconName
        #else
            let icon = defaults.string(forKey: OhmIconBackground.preferenceKey)
        #endif
        self.iconBackground = .named(icon)
    }

    /// Reads again what another device set.
    func reload() {
        let stored = Self(defaults: defaults)
        if stored.mode != mode { mode = stored.mode }
        if stored.defaultCommandBarMode != defaultCommandBarMode {
            defaultCommandBarMode = stored.defaultCommandBarMode
        }
    }
}

/// The page menu's Reader Appearance submenu, which a page shows while Reader is on.
struct BrowserReaderAppearanceMenu: View {
    /// Runs a choice, which a menu that can outlive its page checks first.
    var run: @MainActor (() -> Void) -> Void = { $0() }

    var body: some View {
        Menu("Reader Appearance", systemImage: "textformat.size") { BrowserReaderAppearanceItems(run: run) }
    }
}

/// The theme, font and text size Reader Appearance offers.
struct BrowserReaderAppearanceItems: View {
    // MARK: - Variables

    var run: @MainActor (() -> Void) -> Void = { $0() }
    private let store = BrowserDeviceAppearanceStore.shared

    // MARK: - Body

    var body: some View {
        Group {
            Picker("Theme", selection: choice(\.theme)) {
                ForEach(BrowserReaderTheme.all, id: \.self) { theme in
                    Label(String(localized: theme.title), systemImage: theme.symbol).tag(theme)
                }
            }
            Picker("Font", selection: choice(\.font)) {
                ForEach(BrowserReaderFont.all, id: \.self) { font in
                    Label(String(localized: font.title), systemImage: font.symbol).tag(font)
                }
            }
            Section("Text Size") {
                let size = store.readerAppearance.textSize
                sizeButton("Smaller", symbol: "textformat.size.smaller", size: size.smaller)
                sizeButton("Default", symbol: "textformat.size", size: .standard)
                sizeButton("Larger", symbol: "textformat.size.larger", size: size.larger)
            }
        }
        .pickerStyle(.inline)
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions - Items

    private func choice<Value>(_ path: WritableKeyPath<BrowserReaderAppearance, Value>) -> Binding<Value> {
        Binding {
            store.readerAppearance[keyPath: path]
        } set: { value in
            run { store.readerAppearance[keyPath: path] = value }
        }
    }

    private func sizeButton(_ title: LocalizedStringKey, symbol: String, size: BrowserReaderTextSize) -> some View {
        Button(title, systemImage: symbol) { run { store.readerAppearance.textSize = size } }
            .disabled(size == store.readerAppearance.textSize)
    }
}
