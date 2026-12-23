import SwiftUI

extension DeviceTabs {
    /// What the lists of its tabs are headed.
    var heading: LocalizedStringKey { device.name.isEmpty ? "From Another Device" : "From \(device.name)" }
}

/// A tab open on another device: its site's icon and its title. Choosing it
/// opens the page here and leaves it open there.
struct BrowserDeviceTabRow<Card: ViewModifier>: View {
    // MARK: - Variables

    let tab: TabElsewhere
    let deviceName: String
    let sync: BrowserSync
    let card: Card
    let open: (URL) -> Void

    private var url: URL? { URL(string: tab.url) }

    // MARK: - Body

    var body: some View {
        Button {
            if let url { open(url) }
        } label: {
            HStack(spacing: 10) {
                OrbitSiteIcon(
                    name: url?.host() ?? tab.title, sites: url.flatMap(CredentialOrigin.init(url:)).map { [$0] } ?? [],
                    size: 18)
                Text(verbatim: tab.title.isEmpty ? tab.url : tab.title).lineLimit(1)
            }
            .modifier(card)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Group {
                if let url {
                    Button("Open", systemImage: "arrow.up.forward.app") { open(url) }
                    Button("Copy Link", systemImage: "doc.on.doc") {
                        _ = BrowserPageLinkClipboard.copy(sync.core.linkToCopy(url, title: tab.title))
                    }
                }
                Button(role: .destructive) {
                    sync.close(tab)
                } label: {
                    Label(
                        deviceName.isEmpty ? "Close Tab There" : "Close on \(deviceName)", systemImage: "xmark")
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }
}
