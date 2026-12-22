import AppKit
import SwiftUI

/// The icons of the shown Space's extensions, in the toolbar or the sidebar.
struct WebKitExtensionActions: View {
    // MARK: - Types

    @available(macOS 15.4, *)
    private struct Host {
        let space: SpaceModel
        let store: WebKitExtensionStore
        let profile: WebKitExtensionProfile

        @MainActor var shown: [WebKitExtensionRecord] {
            profile.records.filter { $0.enabled && $0.pinned && profile.contexts[$0.id] != nil }
        }
    }

    // MARK: - Variables

    let model: BrowserRootModel

    /// How many icons show.
    var count: Int {
        guard #available(macOS 15.4, *), let host else { return 0 }
        return host.shown.count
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
            // With the toolbar's own insets, this gives each icon the 36 points the system's take.
            HStack(spacing: 16) {
                ForEach(host.shown) { record in
                    WebKitExtensionActionButton(
                        record: record, profile: host.profile, store: host.store, space: host.space, model: model)
                }
            }
        }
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
            WebKitExtensionIcon(image: action?.icon, size: 16)
                .frame(width: 20, height: 28)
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
