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
            .strokeBorder(Color.accentColor, lineWidth: isShown ? 2 : 0)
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
#endif
