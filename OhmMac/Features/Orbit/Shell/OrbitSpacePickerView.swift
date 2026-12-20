import SwiftUI

/// Native SwiftUI `Menu` with inline Space `Picker` for switching isolated Spaces/profiles
/// and creating or managing Spaces with zero custom popover geometry.
struct OrbitSpacePickerView: View {
    enum Style {
        /// Compact `30 pt` pill used in Topbar mode.
        case topbarPill
        /// Quiet inline header used in Sidebar mode.
        case sidebarHeader
    }

    let model: BrowserRootModel
    var style: Style = .topbarPill

    @Environment(\.browserMacWindows) private var windows
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var spaces: [SpaceModel] {
        model.browser.spaceModels.filter { !model.browser.isDeleting($0.id) }
    }

    private var activeSpace: SpaceModel? {
        model.browser.shownSpace ?? spaces.first
    }

    private var selectionBinding: Binding<UUID> {
        Binding(
            get: { activeSpace?.id ?? UUID() },
            set: { nextID in
                guard nextID != model.browser.selectedSpaceID else { return }
                model.browser.selectSpace(nextID)
                model.pages.selectSpace(accessController: model.spaceAccess)
            }
        )
    }

    var body: some View {
        Menu {
            Group {
                Picker("Spaces", selection: selectionBinding) {
                    ForEach(spaces) { space in
                        Label {
                            if model.spaceAccess.isLocked(space) {
                                Text(verbatim: space.settings.name)
                                    + Text(verbatim: " ")
                                    + Text(Image(systemName: "lock.fill"))
                            } else {
                                Text(verbatim: space.settings.name)
                            }
                        } icon: {
                            Image(systemName: space.settings.symbol.isEmpty ? "circle.grid.2x2" : space.settings.symbol)
                        }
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
                        BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
                    }
                } label: {
                    Label("New Space…", systemImage: "plus")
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
            triggerLabel
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: style == .topbarPill, vertical: true)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(activeSpace?.settings.name ?? String(localized: "Space"))
        .accessibilityHint("Switch Space")
        .accessibilityIdentifier("orbit-space-picker")
    }

    @ViewBuilder
    private var triggerLabel: some View {
        let rawName = activeSpace?.settings.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? String(localized: "Personal") : rawName
        let shape = RoundedRectangle(cornerRadius: OrbitTokens.controlCornerRadius, style: .continuous)

        switch style {
        case .topbarPill:
            HStack(spacing: 5) {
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

        case .sidebarHeader:
            HStack(spacing: 5) {
                Text(verbatim: name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isHovered ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background {
                if isHovered { shape.fill(.quaternary) }
            }
            .contentShape(shape)
        }
    }
}
