import SwiftUI

/// Orbit's signature `Space Name ⌄` pill and frosted `240 pt` popover dropdown
/// for switching isolated Spaces/profiles cleanly.
struct OrbitSpacePickerView: View {
    enum Style {
        /// Compact `30 pt` translucent pill used in Topbar mode.
        case topbarPill
        /// Quiet inline header used in Sidebar mode.
        case sidebarHeader
    }

    let model: BrowserRootModel
    var style: Style = .topbarPill

    @Environment(\.colorScheme) private var colorScheme
    @State private var isPresented = false
    @State private var isHovered = false

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace ?? spaces.first
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            triggerLabel
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            popoverContent
        }
        .accessibilityLabel(activeSpace?.settings.name ?? String(localized: "Space"))
        .accessibilityHint("Switch Space")
        .accessibilityIdentifier("orbit-space-picker")
    }

    @ViewBuilder
    private var triggerLabel: some View {
        let rawName = activeSpace?.settings.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? String(localized: "Personal") : rawName
        let symbol = activeSpace?.settings.symbol

        switch style {
        case .topbarPill:
            HStack(spacing: 5) {
                Text(verbatim: name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
            }
            .padding(.horizontal, 10)
            .frame(height: OrbitTokens.controlHeight)
            .frame(maxWidth: 160)
            .background {
                RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                    .fill(OrbitTokens.spacePillFill(for: colorScheme, isHovered: isHovered || isPresented))
            }
            .overlay {
                if isPresented {
                    RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                        .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous))

        case .sidebarHeader:
            HStack(spacing: 5) {
                Text(verbatim: name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme).opacity(isHovered || isPresented ? 0.9 : 0.6))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background {
                if isHovered || isPresented {
                    RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)
                        .fill(OrbitTokens.hoverFill(for: colorScheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous))
        }
    }

    private var popoverContent: some View {
        VStack(spacing: 0) {
            ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                OrbitSpacePickerRow(
                    space: space,
                    isSelected: space.id == activeSpace?.id,
                    isLocked: model.spaceAccess.isLocked(space)
                ) {
                    selectSpace(space)
                }

                if index < spaces.count - 1 {
                    Rectangle()
                        .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)
                }
            }
        }
        .padding(6)
        .frame(width: 240)
        .background(.ultraThinMaterial)
    }

    private func selectSpace(_ space: SpaceModel) {
        isPresented = false
        guard space.id != model.browser.selectedSpaceID else { return }
        model.browser.selectSpace(space.id)
        model.pages.selectSpace(accessController: model.spaceAccess)
    }
}

private struct OrbitSpacePickerRow: View {
    let space: SpaceModel
    let isSelected: Bool
    let isLocked: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: space.settings.symbol.isEmpty ? "circle.grid.2x2" : space.settings.symbol)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(
                        isSelected
                            ? OrbitTokens.primaryInk(for: colorScheme)
                            : OrbitTokens.secondaryInk(for: colorScheme)
                    )
                    .frame(width: 18)

                Text(verbatim: space.settings.name)
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(OrbitTokens.primaryInk(for: colorScheme))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(OrbitTokens.hoverFill(for: colorScheme))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
