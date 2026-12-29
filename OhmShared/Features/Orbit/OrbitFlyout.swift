import SwiftUI

/// Shared layout tokens and selection fills for value-picker and action flyouts.
enum OrbitFlyout {
    // MARK: - Static Variables

    #if os(macOS)
        /// The corner macOS gives a popover, which the rows follow from inside it.
        private static let popoverRadius: CGFloat = if #available(macOS 26, *) { 20 } else { 12 }
        static let rowHeight: CGFloat = 28
        static let inset: CGFloat = if #available(macOS 26, *) { 8 } else { 6 }
        static let rowRadius: CGFloat = popoverRadius - inset
        static let selectionOpacity: Double = 0.15
    #else
        static let rowHeight: CGFloat = 44
        static let inset: CGFloat = 6
        static let rowRadius: CGFloat = 12
        static let selectionOpacity: Double = 0.18
    #endif

    static func selectionFill(accent: Color) -> Color {
        accent.opacity(selectionOpacity)
    }

    static var hoverFill: Color {
        Color.primary.opacity(0.07)
    }
}

/// One choice or action row inside an Orbit flyout popover. Only the choice in use has the accent, and the row the
/// arrows or pointer reached has a neutral fill, which its picker moves with both.
struct OrbitFlyoutRow<Leading: View, Trailing: View>: View {
    // MARK: - Variables

    let isSelected: Bool
    let isHighlighted: Bool
    var isAction: Bool = false
    let action: () -> Void
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.ohmAccent) private var ohmAccent

    private var rowShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: OrbitFlyout.rowRadius, style: .continuous)
    }

    private var fill: Color {
        if !isAction, isSelected { return OrbitFlyout.selectionFill(accent: ohmAccent) }
        return isHighlighted ? OrbitFlyout.hoverFill : .clear
    }

    // MARK: - Body

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                leading()
                Spacer(minLength: 8)
                trailing()
                if !isAction, isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ohmAccent)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: OrbitFlyout.rowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: rowShape)
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if !os(macOS)
    extension View {
        /// Presents a popover on Ohm's neutral flyout ground across iPhone and iPad.
        func ohmPopover<Content: View>(
            isPresented: Binding<Bool>, arrowEdge: Edge, @ViewBuilder content: @escaping () -> Content
        ) -> some View {
            popover(isPresented: isPresented, arrowEdge: arrowEdge) {
                OrbitMobilePopoverSurface(content: content)
            }
        }
    }

    private struct OrbitMobilePopoverSurface<Content: View>: View {
        @Environment(\.colorScheme) private var colorScheme
        @ViewBuilder let content: () -> Content

        var body: some View {
            content()
                .presentationCompactAdaptation(.popover)
                .presentationBackground(OrbitGround.popover(for: colorScheme))
        }
    }
#endif
