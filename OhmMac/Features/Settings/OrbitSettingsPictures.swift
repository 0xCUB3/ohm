import SwiftUI

/// A row that picks one of a few choices by its picture, as Safari picks a tab layout.
struct OrbitSettingsPictures<Value: Hashable, Picture: View>: View {
    // MARK: - Variables

    let title: LocalizedStringResource
    let choices: [Value]
    @Binding var selection: Value
    let name: (Value) -> String
    @ViewBuilder let picture: (Value) -> Picture
    @State private var hoveredChoice: Value?

    var body: some View {
        OrbitSettingsRow(title) {
            HStack(alignment: .top, spacing: 16) {
                ForEach(choices, id: \.self) { choice in
                    let isSelected = selection == choice
                    Button {
                        selection = choice
                    } label: {
                        VStack(spacing: 4) {
                            framed(choice)
                            Text(verbatim: name(choice))
                                .fontWeight(isSelected ? .medium : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { isHovering in
                        hoveredChoice = isHovering ? choice : (hoveredChoice == choice ? nil : hoveredChoice)
                    }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(title))
            // The label meets the pictures, as in Safari, rather than their titles.
            .alignmentGuide(.firstTextBaseline) { _ in 50 }
            .padding(.bottom, 4)
        }
    }

    // MARK: - Actions - Drawing

    /// The picture at the size of Safari's own, ringed while it is the choice.
    private func framed(_ choice: Value) -> some View {
        let isSelected = selection == choice
        let isHovered = hoveredChoice == choice
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let ringShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return picture(choice)
            .frame(width: 70, height: 48, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(shape)
            .overlay { shape.strokeBorder(.separator.opacity(isSelected ? 0.35 : 0.8), lineWidth: 0.5) }
            .padding(4)
            .overlay {
                if isSelected {
                    ringShape.strokeBorder(Color.accentColor, lineWidth: 2)
                } else if isHovered {
                    ringShape.strokeBorder(.separator, lineWidth: 1.5)
                }
            }
            .accessibilityHidden(true)
    }
}

/// A tab, a field or a line of text in a picture. The accent marks what the choice is about.
struct OrbitSettingsPictureBar: View {
    var isAccent = false
    var width: CGFloat?
    var height: CGFloat = 5

    var body: some View {
        RoundedRectangle(cornerRadius: min(2, height / 2), style: .continuous)
            .fill(isAccent ? Color.accentColor : Color.secondary.opacity(0.35))
            .frame(width: width, height: height)
    }
}

/// The three window buttons in a picture.
struct OrbitSettingsPictureLights: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<3) { _ in Circle().fill(.secondary.opacity(0.75)).frame(width: 3, height: 3) }
        }
    }
}
