import SwiftUI

/// The tabs a prompt goes with, each with a way to take it out, and while the
/// person writes `@`, the ones they could mean.
struct OrbitMobileAskTabs: View {
    // MARK: - Static Variables

    private static let rowLimit = 4

    // MARK: - Variables

    let model: MobileBrowserRootModel

    private var favicons: FaviconAssets { model.browser.core.state.favicons }

    // MARK: - Body

    var body: some View {
        let mentioned = model.mentionedTabs.prefix(Self.rowLimit)
        let attached = model.attachedTabs
        if !mentioned.isEmpty {
            VStack(spacing: 0) {
                ForEach(mentioned) { tab in
                    Button {
                        model.attachMentionedTab(tab.id)
                    } label: {
                        HStack(spacing: 12) {
                            OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 20, cornerRadius: 5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: tab.displayTitle).font(.subheadline)
                                Text(verbatim: OrbitMobileTokens.displayHost(for: tab.address) ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }
            }
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
        if !attached.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attached) { tab in chip(tab) }
                }
            }
            .scrollClipDisabled()
        }
    }

    // MARK: - Actions - Subviews

    private func chip(_ tab: TabStateModel) -> some View {
        HStack(spacing: 6) {
            OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 16, cornerRadius: 4)
            Text(verbatim: tab.displayTitle).lineLimit(1).frame(maxWidth: 140).fixedSize(
                horizontal: true, vertical: false)
            Button("Remove \(tab.displayTitle)", systemImage: "xmark") { model.detachTab(tab.id) }
                .labelStyle(.iconOnly)
                .font(.caption.weight(.semibold))
                .frame(width: 28, height: 34)
                .contentShape(.rect)
                .buttonStyle(.plain)
        }
        .font(.subheadline)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 34)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
    }
}
