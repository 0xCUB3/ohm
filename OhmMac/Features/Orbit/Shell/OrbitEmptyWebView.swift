import AppKit
import SwiftUI

/// Orbit's calm Start Page: a grounded surface with one centered
/// "Search or type a URL" pill that opens the Command Palette, the Space's
/// favorites as quiet tiles, and up to three "Continue" rows for recent Ask
/// threads. Sections without content draw nothing.
///
/// Clicking the empty surface also opens the Command Palette.
struct OrbitEmptyWebView: View {
    let onOpenCommandPalette: () -> Void

    @Environment(BrowserRootModel.self) private var model: BrowserRootModel?
    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.colorScheme) private var colorScheme

    private static let maxFavorites = 8
    private static let maxContinueRows = 3
    private static let contentWidth: CGFloat = 460

    private var favorites: [TabStateModel] {
        guard let model, !model.selectedSpaceIsLocked else { return [] }
        return Array((model.browser.shownSpace?.shownPins ?? []).prefix(Self.maxFavorites))
    }

    private var continueThreads: [BrowserAskThread] {
        guard let model, !model.browser.isPrivateBrowsing, !model.selectedSpaceIsLocked,
            let threads = ohm?.intelligence?.ask.threads
        else { return [] }
        let spaceID = model.browser.shownSpace?.id
        return Array(
            threads
                .filter { !$0.isArchived && !$0.turns.isEmpty && ($0.spaceID == nil || $0.spaceID == spaceID) }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(Self.maxContinueRows)
        )
    }

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .contentShape(Rectangle())
                .onTapGesture { onOpenCommandPalette() }
                .accessibilityHidden(true)

            VStack(spacing: 26) {
                OrbitStartSearchPill(action: onOpenCommandPalette)

                let shownFavorites = self.favorites
                if let model, !shownFavorites.isEmpty {
                    OrbitStartFavoritesGrid(tabs: shownFavorites, model: model)
                }

                let threads = self.continueThreads
                if let model, !threads.isEmpty {
                    OrbitStartContinueSection(threads: threads) { threadID in
                        openThread(threadID, model: model)
                    }
                }
            }
            .frame(maxWidth: Self.contentWidth)
            .padding(.horizontal, 32)
            .padding(.bottom, 48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: OrbitTokens.webViewCornerRadius, style: .continuous)
                .strokeBorder(OrbitTokens.hairlineDivider(for: colorScheme), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: OrbitTokens.webCardShadow(for: colorScheme), radius: 4, y: 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Start Page")
        .accessibilityIdentifier("orbit-empty-canvas")
    }

    private func openThread(_ threadID: UUID, model: BrowserRootModel) {
        guard let ask = ohm?.activate().ask, ask.thread(threadID) != nil else { return }
        ask.selectedThreadID = threadID
        _ = model.browser.openAsk()
        model.pages.select()
    }
}

// MARK: - Search Pill

private struct OrbitStartSearchPill: View {
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(.secondary)
                Text("Search or type a URL")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(verbatim: "⌘L")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            .frame(maxWidth: .infinity)
            .background {
                let shape = Capsule(style: .continuous)
                if #available(macOS 26.0, *) {
                    shape
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(isHovered ? 0.96 : 0.85))
                        .glassEffect(.regular.interactive(), in: shape)
                } else {
                    shape
                        .fill(Color(nsColor: .controlBackgroundColor))
                }
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(isHovered ? 0.8 : 0.55), lineWidth: 0.5)
            }
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.06), radius: isHovered ? 10 : 6, y: 2)
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .accessibilityLabel("Search or type a URL")
        .accessibilityIdentifier("orbit-start-search")
    }
}

// MARK: - Favorites

private struct OrbitStartFavoritesGrid: View {
    let tabs: [TabStateModel]
    let model: BrowserRootModel

    var body: some View {
        let columns = Array(repeating: GridItem(.fixed(84), spacing: 10), count: min(tabs.count, 4))
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(tabs) { tab in
                OrbitStartFavoriteTile(tab: tab, model: model)
            }
        }
    }
}

private struct OrbitStartFavoriteTile: View {
    let tab: TabStateModel
    let model: BrowserRootModel

    @State private var isHovered = false

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            VStack(spacing: 7) {
                OrbitTabFaviconView(
                    tab: tab, favicons: model.browser.core.state.favicons, size: 22, cornerRadius: 5
                )
                .frame(width: 44, height: 44)
                .background {
                    RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                        .overlay {
                            RoundedRectangle(cornerRadius: OrbitTokens.favoriteTileRadius, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(isHovered ? 0.8 : 0.45), lineWidth: 0.5)
                        }
                        .shadow(color: Color.black.opacity(isHovered ? 0.10 : 0.05), radius: isHovered ? 6 : 3, y: 1.5)
                }
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 84)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Continue

private struct OrbitStartContinueSection: View {
    let threads: [BrowserAskThread]
    let onOpen: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Continue")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
            ForEach(threads) { thread in
                OrbitStartContinueRow(thread: thread) { onOpen(thread.id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct OrbitStartContinueRow: View {
    let thread: BrowserAskThread
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var title: String {
        let trimmed = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return thread.turns.last?.prompt ?? "Ask"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Text(verbatim: thread.updatedAt.formatted(.relative(presentation: .named)))
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                        .fill(OrbitTokens.hoverFill(for: colorScheme))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .accessibilityLabel("Continue \(title)")
    }
}
