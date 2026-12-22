import SwiftUI

/// Shared per-site Ad Blocker pause/resume action used consistently across
/// tab context menus, the Command Palette, and the WebKit page context menu.
@MainActor
struct OrbitAdBlockAction {
    let siteSwitch: SiteContentBlockingSwitch

    init?(core: OhmKernel, spaceID: UUID?, url: URL?) {
        guard let siteSwitch = SiteContentBlockingSwitch(core: core, spaceID: spaceID, url: url) else {
            return nil
        }
        self.siteSwitch = siteSwitch
    }

    var isBlocking: Bool { siteSwitch.blocks }
    var host: String { siteSwitch.origin.host }

    var title: String { siteSwitch.menuTitle }

    var systemImage: String { siteSwitch.menuSystemImage }

    /// Toggles per-site content blocking in `core`, reconciles blocking across
    /// active pages, and reloads the affected page.
    @discardableResult
    func perform(
        core: OhmKernel, pages: BrowserPagePool, targetPage: BrowserPage?,
        stillCurrent: @escaping @MainActor () -> Bool = { true }
    ) -> Bool {
        if let targetPage {
            guard
                SiteContentBlockingSwitch(core: core, spaceID: siteSwitch.spaceID, url: targetPage.live.documentURL)
                    == siteSwitch
            else { return false }
        }
        guard (try? core.send(siteSwitch.intent)) != nil else { return false }
        let url = targetPage?.live.documentURL
        Task { @MainActor in
            await pages.reconcileContentBlocking()
            guard stillCurrent(), let target = targetPage, let url, target.live.documentURL == url,
                target.spaceID == siteSwitch.spaceID,
                SiteContentBlockingSwitch(core: core, spaceID: target.spaceID, url: url)?.blocks == !isBlocking
            else { return }
            target.performReload(.standard)
        }
        return true
    }
}

struct BrowserElementPickerBar: View {
    let picker: BrowserElementPicker

    var body: some View {
        HStack(spacing: 10) {
            if picker.selector != nil {
                Button("Select Parent", systemImage: "plus.magnifyingglass", action: picker.widen)
                    .labelStyle(.iconOnly).disabled(!picker.canWiden)
                Button("Select Child", systemImage: "minus.magnifyingglass", action: picker.narrow)
                    .labelStyle(.iconOnly).disabled(!picker.canNarrow)
                Divider().frame(height: 16)
                Button("Zap", action: picker.zap).help("Hide until the page reloads")
                Button("Block", action: picker.block).help("Always hide on this site")
            } else {
                Text("Select an element to hide")
            }
            Button("Cancel", action: picker.cancel)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 16)
        .onDisappear { if picker.isActive { picker.cancel() } }
    }
}
