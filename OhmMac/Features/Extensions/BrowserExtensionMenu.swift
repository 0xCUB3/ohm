import SwiftUI

/// The menu of an extension's toolbar icon, the same whichever engine shows
/// the page.
struct BrowserExtensionMenu: View {
    // MARK: - Variables

    let item: InstalledExtension
    let extensions: BrowserExtensions
    let space: SpaceModel
    let model: BrowserRootModel
    @Environment(\.browserMacWindows) private var windows

    /// The website the menu offers to allow.
    private var host: String? {
        guard let url = model.pages.activePage?.live.displayURL, url.webScheme != nil else { return nil }
        return url.host()
    }

    var body: some View {
        Group {
            if let openSidePanel = extensions.sidePanel(of: item, in: model.pages) {
                Button("Open Side Panel", systemImage: "sidebar.right", action: openSidePanel)
                Divider()
            }
            if item.optionsURL != nil {
                Button("Extension Settings…", systemImage: "gearshape") {
                    extensions.openOptions(item, in: space, page: model.pages.activePage)
                }
            }
            if let access = item.siteAccess, access.onlyOnSites, let host {
                let allowed = access.sites.contains(host)
                Button(
                    allowed ? "Stop Allowing on \(host)" : "Allow on \(host)",
                    systemImage: allowed ? "hand.raised" : "checkmark.circle"
                ) { extensions.setAllowed(!allowed, on: host, of: item, in: space) }
            }
            Button("Remove from Toolbar", systemImage: "pin.slash") { extensions.change(item, .unpin, in: space) }
            Divider()
            Button("Manage Extensions…", systemImage: "puzzlepiece.extension") {
                windows?.openSettings(
                    .extensions, for: BrowserSpaceRuntimeAssignment(space: space), in: model.windowID)
            }
            Button("Remove Extension…", systemImage: "trash", role: .destructive) {
                extensions.confirmRemoval(item, in: space)
            }
            .disabled(!item.changeable)
        }
        .labelStyle(.titleAndIcon)
    }
}
