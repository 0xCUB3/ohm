import SwiftUI

/// Native SwiftUI `Menu` with inline Space `Picker` for switching isolated Spaces/profiles
/// and creating or managing Spaces with zero custom popover geometry.
struct OrbitSpacePickerView: View {
    // MARK: - Types

    enum Style {
        /// Compact `30 pt` pill used in Topbar mode.
        case topbarPill
        /// Quiet inline header used in Sidebar mode.
        case sidebarHeader
        case sidebarFooter
    }

    // MARK: - Variables

    let model: BrowserRootModel
    var style: Style = .topbarPill
    var displayedSpace: SpaceModel?

    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.browserMacWindows) private var windows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeSpace: SpaceModel? {
        displayedSpace ?? model.browser.shownSpace ?? spaces.first
    }

    private var activeSpaceLocked: Bool {
        guard let space = activeSpace else { return false }
        return model.spaceAccess.isLocked(space)
    }

    private var selectionBinding: Binding<UUID> {
        Binding(
            get: { activeSpace?.id ?? UUID() },
            set: { model.commandActions(windows: windows, layoutDirection: layoutDirection).selectSpace($0) }
        )
    }

    // MARK: - Body

    var body: some View {
        Menu {
            Group {
                Picker("Spaces", selection: selectionBinding) {
                    ForEach(spaces) { space in
                        let isLocked = model.spaceAccess.isLocked(space)
                        let title =
                            isLocked
                            ? "\(space.settings.name) (\(String(localized: "Locked")))"
                            : space.settings.name
                        Label(title, systemImage: spaceSymbol(for: space, isLocked: isLocked))
                            .tag(space.id)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()

                Divider()

                Button {
                    do {
                        try model.browser.addSpace()
                    } catch {
                        model.chrome.showNotice(.failure(error.localizedDescription))
                    }
                } label: {
                    Label("New Space", systemImage: "plus")
                }

                Button {
                    guard let space = activeSpace else { return }
                    windows?.openSettings(
                        .spaces,
                        for: BrowserSpaceRuntimeAssignment(space: space),
                        in: model.windowID
                    )
                } label: {
                    Label("Manage Spaces…", systemImage: "gearshape")
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            triggerLabel.accessibilityElement(children: .combine)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: style != .sidebarHeader, vertical: true)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(activeSpace?.settings.name ?? String(localized: "Space"))
        .accessibilityHint("Switch Space")
        .accessibilityIdentifier("orbit-space-picker")
    }

    // MARK: - Actions - Presentation

    @ViewBuilder
    private var triggerLabel: some View {
        let rawName = activeSpace?.settings.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? String(localized: "Personal") : rawName
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)

        switch style {
        case .topbarPill:
            HStack(spacing: 5) {
                if activeSpaceLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: OrbitTokens.controlHeight)
            .frame(maxWidth: 160)
            .background {
                if isHovered { shape.fill(.quaternary) }
            }
            .contentShape(shape)

        case .sidebarFooter:
            if let space = activeSpace {
                Image(systemName: spaceSymbol(for: space, isLocked: activeSpaceLocked))
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 32, height: 32)
                    .orbitGlassSurface(in: Circle(), interactive: true)
                    .help(name)
            }

        case .sidebarHeader:
            HStack(spacing: OrbitSidebarMetrics.iconSpacing) {
                if let space = activeSpace {
                    Image(systemName: spaceSymbol(for: space, isLocked: activeSpaceLocked))
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: OrbitSidebarMetrics.iconSize, height: OrbitSidebarMetrics.iconSize)
                }
                Text(verbatim: name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .opacity(isHovered ? 1 : 0)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, OrbitSidebarMetrics.rowInset)
            .frame(height: OrbitSidebarMetrics.rowHeight)
            .background {
                if isHovered { OrbitSidebarMetrics.rowShape.fill(.quaternary) }
            }
            .contentShape(OrbitSidebarMetrics.rowShape)
        }
    }

    private func spaceSymbol(for space: SpaceModel, isLocked: Bool) -> String {
        if isLocked { return "lock.fill" }
        return space.settings.symbol.isEmpty ? "circle.grid.2x2" : space.settings.symbol
    }
}
