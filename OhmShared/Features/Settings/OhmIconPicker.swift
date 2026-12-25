import SwiftUI

/// The app's icon on each background Ohm ships, and on the Mac a color well
/// for any other. iOS wears only icons an app ships.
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

    var body: some View {
        #if os(macOS)
            HStack(spacing: 4) {
                icons
                ColorPicker(selection: color, supportsOpacity: false) { Text("Color") }
                    .labelsHidden()
                    .help("Color")
                    .padding(4)
                    .overlay { ring(isShown: !OhmIconBackground.all.contains(selection)) }
                    .padding(.leading, 6)
            }
            // The label meets the middle of the icons.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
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
        private var color: Binding<Color> {
            Binding {
                Color(red: selection.color.x, green: selection.color.y, blue: selection.color.z)
            } set: { picked in
                guard let picked = NSColor(picked).usingColorSpace(.sRGB) else { return }
                selection = OhmIconBackground(
                    color: SIMD3(picked.redComponent, picked.greenComponent, picked.blueComponent))
            }
        }
    #endif
}
