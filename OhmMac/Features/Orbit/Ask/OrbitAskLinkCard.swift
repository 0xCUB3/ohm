import AppKit
import SwiftUI

/// What Ohm knows of the page a link in a reply leads to, over the link once the pointer rests on it. One shows at a
/// time, and it asks no site for anything.
@MainActor
final class OrbitAskLinkCard {
    // MARK: - Static Variables

    static let shared = OrbitAskLinkCard()
    private static let delay: Duration = .milliseconds(600)

    // MARK: - Variables

    private let popover = NSPopover()
    private var coming: Task<Void, Never>?
    private weak var text: OrbitAskTextView?
    private var range: NSRange?

    // MARK: - Actions

    /// The pointer is at `point` of `text`, or no longer over it.
    func point(at point: CGPoint?, in text: OrbitAskTextView) {
        guard let point, let links = text.links, let (url, range) = text.link(at: point), url.webScheme != nil else {
            if self.text === text || self.text == nil { hide() }
            return
        }
        guard self.text !== text || self.range != range else { return }
        hide()
        (self.text, self.range) = (text, range)
        coming = Task { [weak self, weak text] in
            guard (try? await Task.sleep(for: Self.delay)) != nil else { return }
            let about = await links.about(url)
            guard !Task.isCancelled, let self, let text, text.window != nil,
                let line = text.lines(of: range).first(where: { $0.insetBy(dx: -2, dy: -2).contains(point) })
            else { return }
            var card = OrbitAskLinkCardView(about: about, site: OrbitAskSites.host(of: url) ?? "", sites: links.sites)
            let host = NSHostingController(rootView: card)
            // As wide as its words on one line, up to the most it may be, where they wrap.
            card.width = min(320, host.view.fittingSize.width)
            host.rootView = card
            // Only the size the content asks for by itself leaves the popover centered on the link.
            host.sizingOptions = .preferredContentSize
            popover.hasFullSizeContent = true
            popover.contentViewController = host
            popover.behavior = .semitransient
            popover.show(relativeTo: line, of: text, preferredEdge: .minY)
        }
    }

    func hide() {
        coming?.cancel()
        (coming, text, range) = (nil, nil, nil)
        if popover.isShown { popover.close() }
    }
}

private struct OrbitAskLinkCardView: View {
    // MARK: - Variables

    let about: OrbitAskLinks.About
    let site: String
    let sites: OrbitAskSites
    var width: CGFloat?

    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Body

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                icon.frame(width: 16, height: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                Text(verbatim: about.title.isEmpty ? site : about.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2)
            }
            Text(verbatim: about.place)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let excerpt = about.excerpt {
                Text(verbatim: excerpt).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
            }
        }
        .padding(12)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: width == nil, vertical: true)
        // Under the arrow too. The reply's words would show through glass alone.
        .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
    }

    // MARK: - Actions - Subviews

    @ViewBuilder
    private var icon: some View {
        if let icon = sites.icons[site].flatMap(\.self),
            let image = OrbitFaviconCache.shared.image(for: icon, targetPoints: 16)
        {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .background { if colorScheme == .dark, OrbitFaviconCache.shared.isDarkMark(icon) { Color.white } }
                .clipShape(.rect(cornerRadius: 3, style: .continuous))
        } else {
            Image(systemName: "globe").foregroundStyle(.secondary)
        }
    }
}
