import Foundation

/// Centralized UI symbol tokens so native Safari++ glyphs stay consistent across macOS and iOS.
public enum OhmSymbol {
    public static let ask = "bubble.left"
}

/// A Space's backdrop and accent: one of the curated presets, or a custom 1–3 stop gradient. Colors are sRGB
/// `0xRRGGBB`. Decoding never throws on odd values; it clamps them, because the session snapshot decodes Spaces
/// strictly and a damaged theme must not cost the whole session.
public struct SpaceTheme: Codable, Sendable, Hashable {
    public enum Preset: String, Codable, Sendable, CaseIterable {
        case mist, sand, slate, indigo, sage, amber, rose, violet, ocean, obsidian
    }

    public static let maxStops = 3
    public static let defaultIntensity = 0.5
    /// Neutral Safari-grade canvas every light backdrop fades toward.
    static let paper: UInt32 = 0xF5F5F7

    /// nil for a custom theme.
    public var preset: Preset?
    /// 1–3 colors. A preset keeps its accent here.
    public var stops: [UInt32]
    /// Degrees clockwise from top-to-bottom. nil keeps each platform's default direction.
    public var angle: Double?
    /// 0 is plain paper, 0.5 is the designed look, 1 is the most vivid.
    public var intensity: Double
    public var mesh: Bool
    public var grain: Bool

    public init(preset: Preset, intensity: Double = defaultIntensity) {
        self.init(preset: preset, stops: [preset.accentHex], angle: nil, intensity: intensity, mesh: false, grain: false)
    }

    public init(custom stops: [UInt32], angle: Double? = nil, intensity: Double = defaultIntensity, mesh: Bool = false, grain: Bool = false) {
        self.init(preset: nil, stops: stops, angle: angle, intensity: intensity, mesh: mesh, grain: grain)
    }

    private init(preset: Preset?, stops: [UInt32], angle: Double?, intensity: Double, mesh: Bool, grain: Bool) {
        self.preset = preset
        self.stops = stops
        self.angle = angle
        self.intensity = intensity
        self.mesh = mesh
        self.grain = grain
        self = sanitized()
    }

    private enum CodingKeys: String, CodingKey { case preset, stops, angle, intensity, mesh, grain }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawPreset = (try? c.decodeIfPresent(String.self, forKey: .preset)).flatMap { $0 }
        self.init(
            preset: rawPreset.flatMap(Preset.init(rawValue:)),
            stops: (try? c.decodeIfPresent([UInt32].self, forKey: .stops)).flatMap { $0 } ?? [],
            angle: (try? c.decodeIfPresent(Double.self, forKey: .angle)).flatMap { $0 },
            intensity: (try? c.decodeIfPresent(Double.self, forKey: .intensity)).flatMap { $0 } ?? Self.defaultIntensity,
            mesh: (try? c.decodeIfPresent(Bool.self, forKey: .mesh)).flatMap { $0 } ?? false,
            grain: (try? c.decodeIfPresent(Bool.self, forKey: .grain)).flatMap { $0 } ?? false
        )
    }

    /// Clamps every field into range: 1–3 stops, intensity 0–1, angle 0..<360.
    public func sanitized() -> SpaceTheme {
        var copy = self
        copy.stops = Array(stops.prefix(Self.maxStops)).map { $0 & 0xFFFFFF }
        if copy.stops.isEmpty { copy.stops = [(preset ?? .mist).accentHex] }
        copy.intensity = intensity.isFinite ? min(max(intensity, 0), 1) : Self.defaultIntensity
        copy.angle = angle.flatMap { $0.isFinite ? ($0.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) : nil }
        return copy
    }

    /// The accent for selection capsules, progress, and badges.
    public var accentHex: UInt32 { preset?.accentHex ?? stops[0] }

    /// Ohm backdrop metadata. These are computed from the look, so the stored fields, Codable, and Hashable stay as
    /// they were. Neutral looks (Neutral Mist or a near-gray accent) stay calm; saturated ones carry more color.
    private var isNeutralLook: Bool { preset == .mist || SpaceColor.hsb(accentHex).saturation < 0.12 }

    /// How much of the Space color shows over the window ground: 0 is none, 1 is full strength.
    public var bannerStrength: Double { isNeutralLook ? 0.10 : 0.25 }

    /// How far a readability scrim fades the backdrop under text. Nothing fades by default.
    public var readabilityFade: Double { 0 }

    /// Grain multiplier: 1 is the full Ohm texture, and saturated looks take a lighter touch.
    public var textureStrength: Double { isNeutralLook ? 1 : 0.5 }

    /// The nearest classic tint, stored in `BrowserSpace.tint` so older builds keep a matching color family.
    public var legacyTint: SpaceTint {
        if let preset { return preset.legacyTint }
        let (hue, saturation, brightness) = SpaceColor.hsb(accentHex)
        if saturation < 0.12 { return brightness < 0.45 ? .graphite : .slate }
        let hues: [(SpaceTint, Double)] = [(.rose, 350), (.amber, 38), (.sage, 160), (.teal, 174), (.cobalt, 217), (.violet, 258)]
        func distance(_ degrees: Double) -> Double {
            let delta = abs(hue * 360 - degrees).truncatingRemainder(dividingBy: 360)
            return min(delta, 360 - delta)
        }
        return hues.min { distance($0.1) < distance($1.1) }!.0
    }

    /// Calm backdrop stops, top to bottom. A preset at the default intensity reproduces its designed stops exactly.
    public func backdrop(isDark: Bool) -> [UInt32] {
        let scale = intensity / Self.defaultIntensity
        if let preset {
            if isDark { return SpaceColor.calmDark(preset.accentHex, neutral: preset == .obsidian || preset == .mist, saturationScale: scale) }
            return preset.lightStops.map { SpaceColor.mix(Self.paper, $0, scale) }
        }
        if isDark {
            guard stops.count > 1 else { return SpaceColor.calmDark(stops[0], saturationScale: scale) }
            return stops.enumerated().map { index, hex in
                let (hue, saturation, _) = SpaceColor.hsb(hex)
                let brightness = 0.16 - 0.05 * Double(index) / Double(stops.count - 1)
                return SpaceColor.macLift(SpaceColor.fromHSB(hue: hue, saturation: min(saturation, 0.21 * scale), brightness: brightness))
            }
        }
        let wash = min(0.16 * scale, 0.45)
        guard stops.count > 1 else { return [SpaceColor.mix(Self.paper, stops[0], wash), SpaceColor.mix(Self.paper, stops[0], wash * 0.3)] }
        return stops.map { SpaceColor.mix(Self.paper, $0, wash) }
    }

    /// A neighbor for "add a color": the same color with its hue turned by `turns` (0–1).
    public static func neighbor(of hex: UInt32, turns: Double = 0.08) -> UInt32 {
        let (hue, saturation, brightness) = SpaceColor.hsb(hex)
        return SpaceColor.fromHSB(hue: hue + turns, saturation: saturation, brightness: brightness)
    }

    /// Gradient endpoints in a top-left-origin unit square: 0° runs top to bottom, 90° left to right.
    public static func gradientPoints(angle: Double) -> (start: (x: Double, y: Double), end: (x: Double, y: Double)) {
        let radians = angle * .pi / 180
        let dx = sin(radians) / 2, dy = cos(radians) / 2
        return ((0.5 - dx, 0.5 - dy), (0.5 + dx, 0.5 + dy))
    }
}

extension SpaceTheme.Preset {
    public var displayName: String {
        switch self {
        case .mist: return "Neutral Mist"
        case .sand: return "Warm Sand"
        case .slate: return "Slate"
        case .indigo: return "Indigo"
        case .sage: return "Sage"
        case .amber: return "Amber"
        case .rose: return "Rose"
        case .violet: return "Violet"
        case .ocean: return "Ocean"
        case .obsidian: return "Obsidian"
        }
    }

    /// The preset matching a classic tint exactly, if any (teal has none and stays a classic look).
    public init?(legacy tint: SpaceTint) {
        switch tint {
        case .slate: self = .slate
        case .cobalt: self = .ocean
        case .sage: self = .sage
        case .amber: self = .amber
        case .rose: self = .rose
        case .violet: self = .violet
        case .graphite: self = .obsidian
        case .teal: return nil
        }
    }

    public var legacyTint: SpaceTint {
        switch self {
        case .mist, .slate: return .slate
        case .sand, .amber: return .amber
        case .indigo, .ocean: return .cobalt
        case .sage: return .sage
        case .rose: return .rose
        case .violet: return .violet
        case .obsidian: return .graphite
        }
    }

    public var accentHex: UInt32 {
        switch self {
        case .mist: return 0x8E9AAF
        case .sand: return 0xC8A27A
        case .indigo: return 0x6366F1
        default: return legacyTint.hexRGB
        }
    }

    /// Light stops. Presets that match a classic tint reuse its stops, so picking one changes nothing on screen.
    var lightStops: [UInt32] {
        switch self {
        case .mist: return [0xF2F2F4, 0xF5F5F7]
        case .sand: return [0xF6EEE2, 0xFBF6EC]
        case .indigo: return [0xEDEDFB, 0xF7F5F2]
        default: return legacyTint.lightBackdrop
        }
    }
}

extension SpaceTint {
    var lightBackdrop: [UInt32] { [lightGradientTopHex, lightGradientBottomHex] }

    /// The classic look of a Space with no theme, identical to what both platforms drew before themes.
    public func backdrop(isDark: Bool) -> [UInt32] {
        isDark ? SpaceColor.calmDark(hexRGB, neutral: self == .graphite) : lightBackdrop
    }
}

/// Everything a backdrop renderer needs. Renderers resolve stops per appearance and compare looks to skip no-op redraws.
public struct SpaceLook: Sendable, Hashable {
    public var theme: SpaceTheme?
    public var tint: SpaceTint

    public init(theme: SpaceTheme?, tint: SpaceTint) {
        self.theme = theme
        self.tint = tint
    }

    public func stops(isDark: Bool) -> [UInt32] { theme?.backdrop(isDark: isDark) ?? tint.backdrop(isDark: isDark) }
    public var angle: Double? { theme?.angle }
    public var mesh: Bool { theme?.mesh ?? false }
    public var grain: Bool { theme?.grain ?? false }
    public var accentHex: UInt32 { theme?.accentHex ?? tint.hexRGB }
    /// A near-gray accent (graphite, obsidian, or a gray custom color) that chrome draws in label ink instead.
    public var isNeutralAccent: Bool { SpaceColor.hsb(accentHex).saturation < 0.12 }
}

extension SpaceTint {
    public var look: SpaceLook { SpaceLook(theme: nil, tint: self) }
}

extension BrowserSpace {
    public var look: SpaceLook { SpaceLook(theme: theme, tint: tint) }

    /// The window gradient stops: the custom theme, else the classic tint look.
    public func backdrop(isDark: Bool) -> [UInt32] { look.stops(isDark: isDark) }

    /// Accent ink for capsules, progress, and badges.
    public var accentHex: UInt32 { look.accentHex }

    /// What the customizer starts from: the saved theme, else the preset matching the classic tint, else the tint's
    /// accent as a one-color custom theme (teal has no preset).
    public var editableTheme: SpaceTheme {
        theme ?? SpaceTheme.Preset(legacy: tint).map { SpaceTheme(preset: $0) } ?? SpaceTheme(custom: [tint.hexRGB])
    }

    /// The Space a fresh install starts with.
    public static func personal(profileID: UUID) -> BrowserSpace {
        var space = BrowserSpace(profileID: profileID, name: "Personal", symbolName: "person", tint: SpaceTheme.Preset.mist.legacyTint)
        space.theme = SpaceTheme(preset: .mist)
        return space
    }

    public static func makePrivate(profileID: UUID, isLocked: Bool) -> BrowserSpace {
        BrowserSpace(profileID: profileID, name: "Private", symbolName: "eye.slash", tint: .graphite, kind: .private, isLocked: isLocked)
    }
}

/// 32 curated SF Symbols for the Space icon picker, four rows of eight. Lock and eye glyphs stay reserved for Private.
public enum SpaceIconCatalog {
    public static let symbols: [String] = [
        "person", "briefcase", "star", "heart", "house", "bookmark", "flag", "bolt",
        "hammer", "terminal", "chevron.left.forwardslash.chevron.right", "cpu", "server.rack", "ladybug", "graduationcap", "chart.bar",
        "book", "newspaper", "music.note", "film", "gamecontroller", "paintpalette", "camera", "photo",
        "cart", "airplane", "leaf", "globe", "building.2", "creditcard", "cup.and.saucer", "pawprint"
    ]

    public static let spokenLabels: [String: String] = [
        "house": "Home",
        "briefcase": "Work",
        "person": "Person",
        "heart": "Heart",
        "star": "Star",
        "bookmark": "Bookmark",
        "flag": "Flag",
        "bolt": "Bolt",
        "hammer": "Build",
        "terminal": "Terminal",
        "chevron.left.forwardslash.chevron.right": "Code",
        "cpu": "Hardware",
        "server.rack": "Servers",
        "ladybug": "Debug",
        "graduationcap": "Study",
        "chart.bar": "Analytics",
        "book": "Reading",
        "newspaper": "News",
        "music.note": "Music",
        "film": "Film",
        "gamecontroller": "Gaming",
        "paintpalette": "Design",
        "camera": "Camera",
        "photo": "Photos",
        "cart": "Shopping",
        "airplane": "Travel",
        "leaf": "Nature",
        "globe": "Web",
        "building.2": "Office",
        "creditcard": "Finance",
        "cup.and.saucer": "Cafe",
        "pawprint": "Pets"
    ]

    public static func accessibilityLabel(for symbol: String) -> String {
        spokenLabels[symbol] ?? symbol.replacingOccurrences(of: ".", with: " ")
    }

    public static func suggested(excluding used: Set<String>) -> String {
        symbols.first { !used.contains($0) } ?? "globe"
    }
}

/// Pure sRGB helpers shared by both platforms' backdrops.
enum SpaceColor {
    static func components(_ hex: UInt32) -> (r: Double, g: Double, b: Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    static func hex(r: Double, g: Double, b: Double) -> UInt32 {
        func byte(_ value: Double) -> UInt32 { UInt32((min(max(value, 0), 1) * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }

    static func mix(_ from: UInt32, _ to: UInt32, _ t: Double) -> UInt32 {
        let a = components(from), b = components(to)
        return hex(r: a.r + (b.r - a.r) * t, g: a.g + (b.g - a.g) * t, b: a.b + (b.b - a.b) * t)
    }

    static func hsb(_ hex: UInt32) -> (hue: Double, saturation: Double, brightness: Double) {
        let (r, g, b) = components(hex)
        let maxValue = max(r, g, b), delta = maxValue - min(r, g, b)
        var hue = 0.0
        if delta > 0 {
            if maxValue == r { hue = (g - b) / delta } else if maxValue == g { hue = (b - r) / delta + 2 } else { hue = (r - g) / delta + 4 }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maxValue == 0 ? 0 : delta / maxValue, maxValue)
    }

    static func fromHSB(hue: Double, saturation: Double, brightness: Double) -> UInt32 {
        let h = (hue - floor(hue)) * 6, sector = Int(h) % 6, f = h - floor(h)
        let p = brightness * (1 - saturation), q = brightness * (1 - saturation * f), t = brightness * (1 - saturation * (1 - f))
        let rgb: (Double, Double, Double) = switch sector {
        case 0: (brightness, t, p)
        case 1: (q, brightness, p)
        case 2: (p, brightness, t)
        case 3: (p, q, brightness)
        case 4: (t, p, brightness)
        default: (brightness, p, q)
        }
        return hex(r: rgb.0, g: rgb.1, b: rgb.2)
    }

    /// The calm dark backdrop: hue kept, saturation capped at 21% and 17%, brightness 16% and 11% on the Mac's
    /// original calibrated scale. A neutral (graphite) Space keeps its fixed charcoal pair.
    static func calmDark(_ accent: UInt32, neutral: Bool = false, saturationScale: Double = 1) -> [UInt32] {
        if neutral { return [0x1E1E1E, 0x161616] }
        let (hue, saturation, _) = hsb(accent)
        return [
            macLift(fromHSB(hue: hue, saturation: min(saturation, 0.21 * saturationScale), brightness: 0.16)),
            macLift(fromHSB(hue: hue, saturation: min(saturation, 0.17 * saturationScale), brightness: 0.11))
        ]
    }

    /// Re-encodes a color built on the Mac's calibrated (gamma 1.8) scale as sRGB. The Mac drew calm dark backdrops with
    /// `NSColor(calibratedHue:)`; iOS meant to match but used sRGB and came out 9–13/255 darker. This matches the Mac's
    /// pixels within 1/255, so both platforms now show the Mac's look.
    static func macLift(_ hex: UInt32) -> UInt32 {
        func lift(_ value: Double) -> Double {
            let linear = pow(value, 1.8)
            return linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        }
        let c = components(hex)
        return self.hex(r: lift(c.r), g: lift(c.g), b: lift(c.b))
    }
}
