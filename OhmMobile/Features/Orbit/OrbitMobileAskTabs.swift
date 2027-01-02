import OhmCore
import SwiftUI

/// Tracks keyboard highlight and Escape dismissal for mobile `@` mention candidates per root model.
@MainActor
@Observable
final class OrbitMobileMentionSelection {
    // MARK: - Variables

    var selectedID: UUID?
    var isDismissed = false

    // MARK: - Actions

    func visibleTabs(for model: MobileBrowserRootModel) -> [TabStateModel] {
        guard !isDismissed else { return [] }
        return Array(model.mentionedTabs.prefix(4))
    }

    func activeTab(for model: MobileBrowserRootModel) -> TabStateModel? {
        let tabs = visibleTabs(for: model)
        return tabs.first { $0.id == selectedID } ?? tabs.first
    }

    func move(by delta: Int, in model: MobileBrowserRootModel) -> Bool {
        let tabs = visibleTabs(for: model)
        guard !tabs.isEmpty else { return false }
        let current = tabs.firstIndex { $0.id == selectedID } ?? 0
        selectedID = tabs[(current + delta + tabs.count) % tabs.count].id
        return true
    }

    func dismiss(for model: MobileBrowserRootModel) -> Bool {
        guard !visibleTabs(for: model).isEmpty else { return false }
        isDismissed = true
        selectedID = nil
        return true
    }

    func sync(with draft: String) {
        let hasMention = BrowserAskMention(in: draft, caret: draft.utf16.count)?.kind == .tabOrFile
        isDismissed = isDismissed && hasMention
        selectedID = nil
    }

    func reset() {
        isDismissed = false
        selectedID = nil
    }
}

/// The tabs and quotes a prompt goes with, each with a way to take it out, and while the
/// person writes `@`, the ones they could mean.
struct OrbitMobileAskTabs: View {
    // MARK: - Variables

    let model: MobileBrowserRootModel

    @Environment(\.ohmAccent) private var ohmAccent

    private var favicons: FaviconAssets { model.browser.core.state.favicons }

    // MARK: - Body

    var body: some View {
        let selection = model.askWindow.mentions
        let mentioned = selection.visibleTabs(for: model)
        let attached = model.attachedTabs
        if !mentioned.isEmpty {
            VStack(spacing: 0) {
                ForEach(mentioned) { tab in
                    let isSelected = tab.id == selection.selectedID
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
                        .background(
                            isSelected ? ohmAccent.opacity(0.15) : .clear,
                            in: .rect(cornerRadius: 16)
                        )
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: .rect(cornerRadius: 22))
        }
        let quotes = model.quotes
        if !attached.isEmpty || !quotes.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(attached) { tab in
                        VersoAttachmentChip(title: tab.displayTitle) {
                            OrbitMobileTabFavicon(tab: tab, favicons: favicons, size: 16, cornerRadius: 4)
                        } onRemove: {
                            model.detachTab(tab.id)
                        }
                    }
                    ForEach(quotes) { quote in chip(quote) }
                }
            }
            .scrollClipDisabled()
        }
    }

    // MARK: - Actions - Subviews

    private func chip(_ quote: ChatQuote) -> some View {
        let quoting = model.askQuoting
        return Menu {
            Group {
                Button(quote.comment == nil ? "Add Comment" : "Edit Comment", systemImage: "pencil") {
                    quoting.edit(quote)
                }
                Button("Go to Quote", systemImage: "text.quote") { quoting.go(to: quote) }
                Button("Remove", systemImage: "xmark", role: .destructive) {
                    model.askStore?.setQuotes(
                        model.quotes.filter { $0.id != quote.id }, for: model.shownChatID)
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            Label {
                Text(verbatim: quote.label).lineLimit(1).frame(maxWidth: 180).fixedSize(
                    horizontal: true, vertical: false)
            } icon: {
                Image(systemName: "text.quote")
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .ohmPopover(isPresented: quoting.isCommenting(on: quote.id), arrowEdge: .bottom) {
            OrbitAskQuoteCommentView(quoting: quoting)
        }
    }
}

struct VersoAttachmentChip<Icon: View>: View {
    let title: String
    var dial: TrustDialMode?
    @ViewBuilder let icon: () -> Icon
    let onRemove: () -> Void
    /// Takes what is only offered so far, which a dashed edge shows.
    var onTake: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if let onTake {
                Button(action: onTake) { label.frame(height: 34).contentShape(.rect) }.buttonStyle(.plain)
            } else {
                label
            }
            Button("Remove \(title)", systemImage: "xmark", action: onRemove)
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
        .overlay {
            if onTake != nil {
                Capsule().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .allowsHitTesting(false)
            }
        }
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        HStack(spacing: 6) {
            icon()
            Text(verbatim: title).lineLimit(1).truncationMode(onTake == nil ? .middle : .tail)
                .frame(maxWidth: 160).fixedSize(horizontal: true, vertical: false)
            if let dial { OrbitAskDialMark(dial: dial).foregroundStyle(.secondary) }
        }
    }
}
