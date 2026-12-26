import SwiftUI

/// The icons of the shown Space's extensions: one item each in the toolbar, a row in the sidebar.
struct WebKitExtensionActions: View {
    // MARK: - Types

    /// One extension as a toolbar lists it, showing or not.
    struct Item: Identifiable, Equatable {
        // MARK: - Static Variables

        private static let prefix = "extension."

        // MARK: - Variables

        let extensionID: String
        let isPinned: Bool
        /// The toolbar item's identifier.
        var id: String { Self.prefix + extensionID }

        // MARK: - Actions

        /// The extension a toolbar item stands for, or nil for any other item.
        static func extensionID(of itemID: String) -> String? {
            itemID.hasPrefix(prefix) ? String(itemID.dropFirst(prefix.count)) : nil
        }
    }

    // MARK: - Variables

    let model: BrowserRootModel

    /// Every extension that is on, for the toolbar to show or to offer in its customization palette.
    var items: [Item] { enabled.map { Item(extensionID: $0.id, isPinned: $0.pinned) } }

    /// The shown Space, where its extensions may run and show.
    var space: SpaceModel? {
        model.browser.isPrivateBrowsing || model.selectedSpaceIsLocked ? nil : model.browser.shownSpace
    }

    fileprivate var enabled: [InstalledExtension] {
        guard let space, let extensions = model.browser.core.engines.macExtensions else { return [] }
        return extensions.installed(in: space).filter(\.enabled)
    }

    var body: some View {
        let shown = enabled.filter(\.pinned)
        if !shown.isEmpty {
            HStack(spacing: 16) { ForEach(shown, content: button) }
        }
    }

    // MARK: - Actions - Toolbar

    /// The button of one toolbar item. With the toolbar's own insets it is as wide as the system's.
    @ViewBuilder
    func button(for item: Item) -> some View {
        if let installed = enabled.first(where: { $0.id == item.extensionID }) { button(installed) }
    }

    func title(of item: Item) -> String { enabled.first { $0.id == item.extensionID }?.name ?? "" }

    func icon(for item: Item) -> NSImage? {
        guard let space, let extensions = model.browser.core.engines.macExtensions,
            let installed = enabled.first(where: { $0.id == item.extensionID }),
            let image = extensions.action(of: installed, in: model.pages, space: space).icon?.copy() as? NSImage
        else { return nil }
        // Keep the original representations at their native resolution for Retina menus.
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    func perform(_ item: Item) {
        guard let space, let installed = enabled.first(where: { $0.id == item.extensionID }) else { return }
        model.browser.core.engines.macExtensions?.perform(installed, in: model.pages, space: space)
    }

    /// Keeps which icons the person added to the toolbar or took out of it.
    func setPinned(_ pinned: Bool, _ extensionIDs: [String]) {
        guard let space, let extensions = model.browser.core.engines.macExtensions else { return }
        for item in enabled where extensionIDs.contains(item.id) {
            extensions.change(item, pinned ? .pin : .unpin, in: space)
        }
    }

    @ViewBuilder
    private func button(_ item: InstalledExtension) -> some View {
        if let space, let extensions = model.browser.core.engines.macExtensions {
            WebKitExtensionActionButton(item: item, extensions: extensions, space: space, model: model)
        }
    }
}

/// Resolve the current Space when the menu opens, even when the toolbar reused the item.
struct WebKitExtensionOverflowMenu: View {
    let actions: WebKitExtensionActions
    let item: WebKitExtensionActions.Item

    var body: some View {
        if let space = actions.space, let extensions = actions.model.browser.core.engines.macExtensions,
            let installed = actions.enabled.first(where: { $0.id == item.extensionID })
        {
            let action = extensions.action(of: installed, in: actions.model.pages, space: space)
            Button(action.label, systemImage: "play") { actions.perform(item) }
                .labelStyle(.titleAndIcon)
                .disabled(!action.isEnabled)
            Divider()
            BrowserExtensionMenu(item: installed, extensions: extensions, space: space, model: actions.model)
        }
    }
}

private struct WebKitExtensionActionButton: View {
    // MARK: - Variables

    let item: InstalledExtension
    let extensions: BrowserExtensions
    let space: SpaceModel
    let model: BrowserRootModel

    var body: some View {
        let action = extensions.action(of: item, in: model.pages, space: space)
        Button {
            model.chrome.dismissCommandPalette()
            extensions.perform(item, in: model.pages, space: space)
        } label: {
            // The title names the item in the customization palette.
            Label {
                Text(verbatim: item.name)
            } icon: {
                BrowserExtensionIcon(image: action.icon, size: 16).frame(width: 20, height: 28)
            }
            .labelStyle(.iconOnly)
            .overlay(alignment: .bottomTrailing) {
                if !action.badge.isEmpty {
                    Text(verbatim: String(action.badge.prefix(4)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, maxWidth: 26, minHeight: 11)
                        .background(OhmStatusTone.danger.color, in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(!action.isEnabled)
        .background { BrowserExtensionAnchor(extensionID: item.id) }
        .help(action.label)
        .accessibilityLabel(item.name)
        .task(id: item.version) { await extensions.loadIcon(of: item, in: space) }
        .contextMenu {
            BrowserExtensionMenu(item: item, extensions: extensions, space: space, model: model)
                .labelStyle(.titleAndIcon)
        }
    }
}
