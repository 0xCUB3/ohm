import AppKit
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

    @available(macOS 15.4, *)
    private struct Host {
        let space: SpaceModel
        let store: WebKitExtensionStore
        let profile: WebKitExtensionProfile

        @MainActor var running: [WebKitExtensionRecord] {
            profile.records.filter { $0.enabled && profile.contexts[$0.id] != nil }
        }
        @MainActor var shown: [WebKitExtensionRecord] { running.filter(\.pinned) }
    }

    // MARK: - Variables

    let model: BrowserRootModel

    /// Every running extension, for the toolbar to show or to offer in its customization palette.
    var items: [Item] {
        guard #available(macOS 15.4, *), let host else { return [] }
        return host.running.map { Item(extensionID: $0.id, isPinned: $0.pinned) }
    }

    @available(macOS 15.4, *)
    private var host: Host? {
        guard !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let space = model.browser.shownSpace, let store = model.browser.core.engines.webKitExtensions,
            // Reading the core's list redraws the row once a profile starts or changes.
            model.browser.core.state.installedExtensions[.webKit]?[space.profileID] != nil,
            let profile = store.profile(space.profileID)
        else { return nil }
        return Host(space: space, store: store, profile: profile)
    }

    var body: some View {
        if #available(macOS 15.4, *), let host, !host.shown.isEmpty {
            HStack(spacing: 16) { ForEach(host.shown) { button(for: $0, in: host) } }
        }
    }

    // MARK: - Actions - Toolbar

    /// The button of one toolbar item. With the toolbar's own insets it is as wide as the system's.
    @ViewBuilder
    func button(for item: Item) -> some View {
        if #available(macOS 15.4, *), let host, let record = host.profile.record(item.extensionID) {
            button(for: record, in: host)
        }
    }

    /// Keeps which icons the person added to the toolbar or took out of it.
    func setPinned(_ pinned: Bool, _ extensionIDs: [String]) {
        guard #available(macOS 15.4, *), let host else { return }
        for extensionID in extensionIDs { host.store.change(extensionID, pinned ? .pin : .unpin, in: host.space.id) }
    }

    @available(macOS 15.4, *)
    private func button(for record: WebKitExtensionRecord, in host: Host) -> some View {
        WebKitExtensionActionButton(
            record: record, profile: host.profile, store: host.store, space: host.space, model: model)
    }
}

@available(macOS 15.4, *)
private struct WebKitExtensionActionButton: View {
    // MARK: - Variables

    let record: WebKitExtensionRecord
    let profile: WebKitExtensionProfile
    let store: WebKitExtensionStore
    let space: SpaceModel
    let model: BrowserRootModel
    @Environment(\.browserMacWindows) private var windows

    var body: some View {
        let action = profile.action(of: record.id, in: model.pages)
        Button {
            model.chrome.dismissCommandPalette()
            store.perform(record.id, in: model.pages)
        } label: {
            // The title names the item in the customization palette.
            Label {
                Text(verbatim: record.name)
            } icon: {
                WebKitExtensionIcon(image: action?.icon, size: 16).frame(width: 20, height: 28)
            }
            .labelStyle(.iconOnly)
            .overlay(alignment: .bottomTrailing) {
                if let badge = action?.badge, !badge.isEmpty {
                    Text(verbatim: badge)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, minHeight: 11)
                        .background(.red, in: Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(action?.isEnabled == false)
        .background { WebKitExtensionAnchor(extensionID: record.id) }
        .help(action?.label ?? record.name)
        .accessibilityLabel(record.name)
        .contextMenu {
            Group {
                if profile.contexts[record.id]?.optionsPageURL != nil {
                    Button("Extension Settings…", systemImage: "gearshape") {
                        store.openOptions(record.id, in: space)
                    }
                }
                Button("Remove from Toolbar", systemImage: "pin.slash") {
                    store.change(record.id, .unpin, in: space.id)
                }
                Divider()
                Button("Manage Extensions…", systemImage: "puzzlepiece.extension") {
                    windows?.openSettings(
                        .extensions, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
                }
                Button("Remove Extension…", systemImage: "trash") { store.confirmRemoval(record.id, in: space) }
            }
            .labelStyle(.titleAndIcon)
        }
    }
}

/// An extension's artwork, or a puzzle piece for one without any.
struct WebKitExtensionIcon: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        if let image {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        } else {
            Image(systemName: "puzzlepiece.extension").frame(width: size, height: size)
        }
    }
}

/// Marks where an extension's icon is, for its popup to point at.
struct WebKitExtensionAnchor: NSViewRepresentable {
    // MARK: - Types

    final class Marker: NSView {
        var extensionID = ""
    }

    // MARK: - Static Variables

    private static let markers = NSHashTable<Marker>.weakObjects()

    // MARK: - Variables

    let extensionID: String

    // MARK: - Actions - View

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        Self.markers.add(marker)
        return marker
    }

    func updateNSView(_ marker: Marker, context: Context) { marker.extensionID = extensionID }

    static func view(for extensionID: String, in window: NSWindow) -> NSView? {
        markers.allObjects.first {
            $0.extensionID == extensionID && $0.window === window && !$0.isHiddenOrHasHiddenAncestor
        }
    }
}

@available(macOS 15.4, *)
extension Engines {
    /// WebKit's extensions, when the composition runs them.
    var webKitExtensions: WebKitExtensionStore? { webKit?.extensions as? WebKitExtensionStore }
}
