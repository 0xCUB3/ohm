import SwiftUI

/// The app's icon on each background Ohm ships, and on the Mac one more that
/// opens the Colors panel for any other. iOS wears only icons an app ships.
struct OhmIconPicker: View {
    // MARK: - Static Variables

    #if os(macOS)
        private static let side: CGFloat = 48
    #else
        private static let side: CGFloat = 74
    #endif
    /// Drawn once, as they never change.
    private static let pictures = OhmIconBackground.all.map { $0.image(side: Int(side * 3)) }
    #if !os(macOS)
        private static let gridColumns = Array(repeating: GridItem(spacing: 0), count: 4)
    #endif

    // MARK: - Variables

    @Binding var selection: OhmIconBackground
    @Environment(\.ohmAccent) private var ohmAccent
    #if os(macOS)
        @State private var well = OhmIconColorWell()
    #endif

    var body: some View {
        #if os(macOS)
            HStack(spacing: 4) {
                icons
                customIcon
            }
            // The label meets the middle of the icons.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            .onDisappear { well.close() }
        #else
            LazyVGrid(columns: Self.gridColumns) { icons }
        #endif
    }

    // MARK: - Actions - Drawing

    private var icons: some View {
        ForEach(Array(zip(OhmIconBackground.all, Self.pictures)), id: \.0) { background, picture in
            Button {
                selection = background
            } label: {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable()
                        .frame(width: Self.side, height: Self.side)
                        .overlay { ring(isShown: selection == background) }
                }
            }
            .buttonStyle(.plain)
            .help(Text(background.title))
            .accessibilityLabel(Text(background.title))
            .accessibilityAddTraits(selection == background ? .isSelected : [])
        }
    }

    private func ring(isShown: Bool) -> some View {
        RoundedRectangle(cornerRadius: Self.side * 0.24, style: .continuous)
            .strokeBorder(ohmAccent, lineWidth: isShown ? 2 : 0)
    }

    #if os(macOS)
        /// The icon on the person's own color, or an empty one until they pick it.
        private var customIcon: some View {
            let isCustom = !OhmIconBackground.all.contains(selection)
            let picture = isCustom ? selection.image(side: Int(Self.side * 3)) : nil
            return Button {
                well.open(on: selection) { selection = $0 }
            } label: {
                ZStack {
                    if let picture {
                        Image(decorative: picture, scale: 1).resizable()
                    } else {
                        RoundedRectangle(cornerRadius: Self.side * 0.2, style: .continuous)
                            .fill(.quaternary)
                            .padding(Self.side * 0.08)
                    }
                    Image(systemName: "eyedropper")
                        .font(.system(size: isCustom ? 9 : 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(isCustom ? 4 : 0)
                        .background { if isCustom { Circle().fill(Color(nsColor: .windowBackgroundColor)) } }
                        .frame(
                            maxWidth: .infinity, maxHeight: .infinity, alignment: isCustom ? .bottomTrailing : .center)
                }
                .frame(width: Self.side, height: Self.side)
                .overlay { ring(isShown: isCustom) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Custom Color")
            .accessibilityLabel("Custom Color")
            .accessibilityAddTraits(isCustom ? .isSelected : [])
        }
    #endif
}

#if os(macOS)
    /// The color well behind the custom icon. It is in no window, and has the
    /// Colors panel to itself while it is open, as any other well does.
    @MainActor
    private final class OhmIconColorWell: NSObject {
        // MARK: - Variables

        private lazy var well: NSColorWell = {
            let well = NSColorWell()
            well.supportsAlpha = false
            well.target = self
            well.action = #selector(pick)
            return well
        }()
        private var onPick: ((OhmIconBackground) -> Void)?

        // MARK: - Actions - Panel

        func open(on background: OhmIconBackground, onPick: @escaping (OhmIconBackground) -> Void) {
            let color = background.color
            well.color = NSColor(srgbRed: color.x, green: color.y, blue: color.z, alpha: 1)
            self.onPick = onPick
            well.activate(true)
        }

        func close() {
            guard onPick != nil else { return }
            onPick = nil
            if well.isActive { NSColorPanel.shared.close() }
            well.deactivate()
        }

        @objc private func pick() {
            guard let picked = well.color.usingColorSpace(.sRGB) else { return }
            onPick?(
                OhmIconBackground(
                    color: SIMD3(picked.redComponent, picked.greenComponent, picked.blueComponent)))
        }
    }
#else
    /// The app-wide highlight color on iOS and iPadOS. Every one is a color of its own, Ohm's too: UIKit's controls
    /// can keep the last tint they had when the next is none.
    struct OhmMobileAccentColor: RawRepresentable, Hashable, Identifiable, Sendable {
        // MARK: - Static Variables

        static let storageKey = "ohm.mobile.accentColor"

        static let ohm = OhmMobileAccentColor(
            rawValue: "ohm",
            title: "Ohm",
            swatch: UIColor {
                $0.userInterfaceStyle == .dark
                    ? UIColor(red: 255 / 255, green: 162 / 255, blue: 102 / 255, alpha: 1)
                    : UIColor(red: 190 / 255, green: 78 / 255, blue: 32 / 255, alpha: 1)
            })
        static let blue = OhmMobileAccentColor(rawValue: "blue", title: "Blue", swatch: .systemBlue)
        static let indigo = OhmMobileAccentColor(rawValue: "indigo", title: "Indigo", swatch: .systemIndigo)
        static let purple = OhmMobileAccentColor(rawValue: "purple", title: "Purple", swatch: .systemPurple)
        static let pink = OhmMobileAccentColor(rawValue: "pink", title: "Pink", swatch: .systemPink)
        static let red = OhmMobileAccentColor(rawValue: "red", title: "Red", swatch: .systemRed)
        static let orange = OhmMobileAccentColor(rawValue: "orange", title: "Orange", swatch: .systemOrange)
        static let green = OhmMobileAccentColor(rawValue: "green", title: "Green", swatch: .systemGreen)
        static let teal = OhmMobileAccentColor(rawValue: "teal", title: "Teal", swatch: .systemTeal)
        static let graphite = OhmMobileAccentColor(rawValue: "graphite", title: "Graphite", swatch: .systemGray)

        static let all: [OhmMobileAccentColor] = [
            .ohm, .blue, .indigo, .purple, .pink, .red, .orange, .green, .teal, .graphite,
        ]

        // MARK: - Variables

        let rawValue: String
        let title: LocalizedStringResource
        /// The swatch in dark appearance, and as `fillColor` in light, where it colors text on white.
        let tintColor: Color?
        /// The swatch, darkened in its own hue where white on it, or it on white, would have less than 4.5:1.
        let fillColor: Color
        /// The color as the picker shows it.
        let swatchColor: Color

        var id: String { rawValue }

        // MARK: - Initializers

        init?(rawValue: String) {
            guard let match = Self.all.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = match
        }

        private init(rawValue: String, title: LocalizedStringResource, swatch: UIColor) {
            let fill = Self.legible(swatch.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)))
            self.rawValue = rawValue
            self.title = title
            self.tintColor = Color(
                uiColor: UIColor { $0.userInterfaceStyle == .dark ? swatch.resolvedColor(with: $0) : fill })
            self.fillColor = Color(uiColor: fill)
            self.swatchColor = Color(uiColor: swatch)
        }

        // MARK: - Actions - Appearance

        private static func legible(_ color: UIColor) -> UIColor {
            let linear = Color(uiColor: color).resolve(in: EnvironmentValues())
            let luminance = 0.2126 * linear.linearRed + 0.7152 * linear.linearGreen + 0.0722 * linear.linearBlue
            // A little under what 4.5:1 allows, for the rounding to 8 bits.
            let most: Float = 1.05 / 4.55 - 0.05
            guard luminance > most else { return color }
            let share = most / luminance
            return UIColor(
                Color(
                    .sRGBLinear, red: Double(linear.linearRed * share), green: Double(linear.linearGreen * share),
                    blue: Double(linear.linearBlue * share)))
        }
    }

    // MARK: - Hashable

    extension OhmMobileAccentColor {
        static func == (lhs: OhmMobileAccentColor, rhs: OhmMobileAccentColor) -> Bool {
            lhs.rawValue == rhs.rawValue
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(rawValue)
        }
    }

    /// Circular swatch picker for choosing Ohm's highlight color on iOS and iPadOS.
    struct OhmAccentColorPicker: View {
        // MARK: - Static Variables

        private static let swatchSize: CGFloat = 26
        private static let ringSize: CGFloat = 33
        private static let hitSize: CGFloat = 44
        private static let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)

        // MARK: - Variables

        @Binding var selection: OhmMobileAccentColor
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { swatches }
                LazyVGrid(columns: Self.gridColumns, spacing: 2) { swatches }
            }
            .padding(.vertical, 2)
        }

        // MARK: - Actions - Drawing

        private var swatches: some View {
            ForEach(OhmMobileAccentColor.all) { option in
                let isSelected = selection == option
                let swatch = option.swatchColor
                Button {
                    selection = option
                } label: {
                    Circle()
                        .fill(swatch)
                        .frame(width: Self.swatchSize, height: Self.swatchSize)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14), lineWidth: 0.5)
                        }
                        .overlay {
                            Circle()
                                .strokeBorder(swatch, lineWidth: isSelected ? 2 : 0)
                                .frame(width: Self.ringSize, height: Self.ringSize)
                        }
                        .frame(width: Self.hitSize, height: Self.hitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(option.title))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
#endif
