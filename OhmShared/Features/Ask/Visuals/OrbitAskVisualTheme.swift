import SwiftUI

/// The chat's look as the CSS variables a visual draws with.
struct OrbitAskVisualTheme: Equatable, Sendable {
    // MARK: - Static Variables

    /// Six hues that stay apart for color-blind readers when used in this
    /// order, for light and for dark. Native charts draw with them too.
    private static let chart = [
        ("257de0", "338ced"), ("f47230", "e76624"), ("00b894", "00a888"),
        ("f2a600", "d28e05"), ("ee7fac", "e24d8b"), ("008a17", "0aac23"),
    ]

    // MARK: - Variables

    let isDark: Bool
    let increasedContrast: Bool
    /// The accent the chat has, as `#rrggbb`.
    let accent: String
    /// The accent itself, for sliders and boxes, which the system brightens in the dark on its own.
    private let control: String
    let fontSize: CGFloat

    var scheme: String { isDark ? "dark" : "light" }

    /// What an exported picture lies on, since a file has no chat behind it.
    var ground: Color {
        guard isDark else { return .white }
        var darkEnvironment = EnvironmentValues()
        darkEnvironment.colorScheme = .dark
        #if os(macOS)
            let resolved = Color(nsColor: .windowBackgroundColor).resolve(in: darkEnvironment)
        #else
            let resolved = Color(uiColor: .systemBackground).resolve(in: darkEnvironment)
        #endif
        return Color(red: Double(resolved.red), green: Double(resolved.green), blue: Double(resolved.blue))
    }

    var accentColor: Color { Color(hex: String(accent.dropFirst())) }
    var chartColors: [Color] { Self.chart.map { Color(hex: isDark ? $0.1 : $0.0) } }

    /// Every fill is see-through, so a visual looks at home on whatever the chat lies on.
    var values: [String: String] {
        let ink = isDark ? "255, 255, 255" : "0, 0, 0"
        var values = [
            "bg": "transparent",
            "fg": "rgba(\(ink), \(isDark ? 0.92 : 0.88))",
            "muted": "rgba(\(ink), \(isDark ? 0.58 : 0.54))",
            "surface": "rgba(\(ink), 0.05)",
            "surface-strong": "rgba(\(ink), \(isDark ? 0.10 : 0.07))",
            "surface-hover": "rgba(\(ink), \(isDark ? 0.15 : 0.11))",
            "border": "rgba(\(ink), \(isDark ? 0.14 : 0.12))",
            "quote": "rgba(\(ink), 0.35)",
            "accent": accent,
            "control": control,
            "accent-fg": "#ffffff",
            "focus": "color-mix(in srgb, \(accent) 45%, transparent)",
            "selection": "color-mix(in srgb, \(accent) 30%, transparent)",
            "good": isDark ? "#30d158" : "#248a3d",
            "warn": isDark ? "#ff9f0a" : "#b25000",
            "bad": isDark ? "#ff6961" : "#d70015",
            "tip": isDark ? "#48484a" : "#2c2c2e",
            "tip-fg": "#ffffff",
            "map-land": isDark ? "#4a4a4c" : "#d3d3d6",
            "map-line": isDark ? "#2c2c2e" : "#f5f5f7",
            "radius": "10px",
            "font": #"-apple-system, system-ui, sans-serif"#,
            "mono": #"ui-monospace, "SF Mono", Menlo, monospace"#,
            "font-size": "\(fontSize)px",
        ]
        if increasedContrast {
            values["fg"] = "rgb(\(ink))"
            values["muted"] = "rgba(\(ink), 0.8)"
            values["border"] = "rgba(\(ink), 0.48)"
        }
        for (index, color) in Self.chart.enumerated() {
            values["chart-\(index + 1)"] = "#" + (isDark ? color.1 : color.0)
        }
        return values
    }

    // MARK: - Initializers

    init(colorScheme: ColorScheme, environment: EnvironmentValues, fontSize: CGFloat) {
        let isDark = colorScheme == .dark
        self.isDark = isDark
        increasedContrast = environment.colorSchemeContrast == .increased
        let resolved = Color.accentColor.resolve(in: environment)
        // On a dark ground the accent is lifted a little, since visuals write with it too.
        let channels = [resolved.red, resolved.green, resolved.blue]
        accent = Self.hex(channels.map { isDark ? $0 + (1 - $0) * 0.18 : $0 })
        control = Self.hex(channels)
        self.fontSize = fontSize
    }

    // MARK: - Actions

    private static func hex(_ channels: [Float]) -> String {
        "#" + channels.map { String(format: "%02x", byte($0)) }.joined()
    }

    private static func byte(_ channel: Float) -> Int {
        Int((min(max(channel, 0), 1) * 255).rounded())
    }
}

extension Color {
    /// A color from the `rrggbb` this file spells its palette with.
    fileprivate init(hex: String) {
        let value = Int(hex, radix: 16) ?? 0
        self.init(
            red: Double(value >> 16 & 0xff) / 255, green: Double(value >> 8 & 0xff) / 255,
            blue: Double(value & 0xff) / 255)
    }
}
