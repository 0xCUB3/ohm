import SwiftUI

/// The selected tab of the compact strip, which is its address field too. It keeps its own hover, so the pointer never
/// makes the strip again.
struct OrbitCompactAddressPill: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let width: CGFloat
    /// Whether it can be closed by a button. As in Safari, the only tab can't.
    let isClosable: Bool
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let showsClose = isClosable && isHovered
        let field = OrbitCompactAddressField(
            model: model, tab: assignment, width: width,
            audio: OrbitTabAudioButton(pages: model.pages, matching: assignment),
            isHovered: isHovered, showsClose: showsClose)
        field
            .modifier(
                OrbitTabBehavior(
                    tab: tab, space: space, model: model, isSelected: true, isInStrip: true, isNamed: false,
                    accessories: { _ in
                        if showsClose, let place = field.layout.close {
                            BrowserTabCloseButton(
                                tab: tab, space: space, model: model, height: OrbitCompactTabLayout.pillHeight,
                                isCompact: true
                            )
                            .padding(.leading, place.lowerBound)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    },
                    fieldItems: {
                        Divider()
                        BrowserLocationMenuItems(model: model, tab: assignment, isInTabMenu: true)
                    })
            )
            .onHover { isHovered = $0 }
    }
}

/// An address at rest in the compact strip: the site's icon and domain centered as one, with the page's buttons at the
/// end, Reload among them only under the pointer.
struct OrbitCompactAddressField: View {
    // MARK: - Static Variables

    private static let font = NSFont.systemFont(ofSize: 13)
    private static let buttonWidth: CGFloat = 22
    private static let buttonInset: CGFloat = 5
    private static let engineSpacing: CGFloat = 6
    private static let roomyWidth: CGFloat = 240

    // MARK: - Variables

    let model: BrowserRootModel
    let width: CGFloat
    let isHovered: Bool
    let showsClose: Bool
    let layout: OrbitCompactTabLayout
    private let tab: BrowserTabRuntimeAssignment?
    private let label: BrowserLocationLabel
    private let audio: OrbitTabAudioButton?
    private let isRoomy: Bool
    private let showsPageMenu: Bool
    private let showsReload: Bool
    private let showsTranslation: Bool
    private let showsEngine: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - Initializers

    init(
        model: BrowserRootModel, tab: BrowserTabRuntimeAssignment? = nil, width: CGFloat,
        audio: OrbitTabAudioButton? = nil, isHovered: Bool = false, showsClose: Bool = false
    ) {
        let label = BrowserLocationLabel(model: model, inTab: true)
        let isRoomy = width >= Self.roomyWidth
        // The buttons a narrow tab has no room for go, the least needed first, so none reaches the close button.
        var trailing = Self.buttonInset
        func fits(_ buttonWidth: CGFloat) -> Bool {
            guard trailing + buttonWidth <= width - OrbitCompactTabLayout.selectedReserve else { return false }
            trailing += buttonWidth
            return true
        }
        self.audio = audio.flatMap { fits(Self.buttonWidth) ? $0 : nil }
        showsPageMenu = label.page != nil && fits(Self.buttonWidth)
        showsReload = label.page != nil && isHovered && fits(Self.buttonWidth)
        // The engine's and translation's own buttons, which any field has.
        let sharedButtonWidth = BrowserFieldButtonStyle().size.width
        showsTranslation =
            label.page.map { BrowserTranslationButton(page: $0).isShown } == true && fits(sharedButtonWidth)
        showsEngine =
            label.page?.corePage.unusualEngine.map { engine in
                let name = OrbitFadingTitle.measuredWidth(
                    of: String(localized: engine.title), font: .systemFont(ofSize: 11))
                return fits(isRoomy ? ceil(name) + Self.engineSpacing : sharedButtonWidth)
            } == true
        self.model = model
        self.tab = tab
        self.width = width
        self.isHovered = isHovered
        self.showsClose = showsClose
        self.label = label
        self.isRoomy = isRoomy
        layout = .selected(
            width: width, title: ceil(OrbitFadingTitle.measuredWidth(of: label.text, font: Self.font)),
            trailing: trailing)
    }

    // MARK: - Body

    var body: some View {
        let hidesIcon = layout.hidesIcon(showsClose: showsClose)
        ZStack(alignment: .trailing) {
            Button {
                model.chrome.openLocation(label.location)
            } label: {
                ZStack(alignment: .leading) {
                    label.icon.frame(width: OrbitSidebarMetrics.iconSize)
                        // It goes at once, so that it and the close button are never seen through each other.
                        .opacity(hidesIcon ? 0 : 1)
                        .animation(
                            hidesIcon ? nil : OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion),
                            value: hidesIcon
                        )
                        .padding(.leading, layout.iconLeading)
                    OrbitFadingTitle(
                        text: label.text, font: Self.font, knownWidth: layout.titleWidth,
                        keepsEnd: !label.location.isEmpty
                    )
                    .frame(width: layout.titleWidth, alignment: .leading)
                    .padding(.leading, layout.titleLeading)
                }
                .font(.system(size: 13))
                .foregroundStyle(label.isPlaceholder ? .secondary : .primary)
                .frame(width: width, height: OrbitCompactTabLayout.pillHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OrbitTabPress(tab: tab == nil ? nil : label.tab) { model.chrome.openLocation(label.location) })
            .accessibilityLabel("Smart Search Field").accessibilityValue(label.text)
            buttons.padding(.trailing, Self.buttonInset)
        }
        .background { if isHovered { OrbitTokens.compactSelectedHover(for: colorScheme) } }
        .overlay(alignment: .bottom) { BrowserLoadingBar(page: label.page).frame(height: 2) }
        .clipShape(Capsule())
        .onHover { if $0 { Task { await OrbitAddressPasteboard.shared.detect() } } }
        .disabled(model.selectedSpaceIsLocked)
    }

    @ViewBuilder
    private var buttons: some View {
        let style = BrowserFieldButtonStyle(symbolSize: 12.5, size: CGSize(width: Self.buttonWidth, height: 24))
        HStack(spacing: 0) {
            if let audio { audio.frame(width: Self.buttonWidth) }
            if let page = label.page {
                if showsEngine {
                    BrowserFieldEngineIndicator(page: page, isRoomy: isRoomy)
                        .padding(.trailing, isRoomy ? Self.engineSpacing : 0)
                }
                if showsTranslation { BrowserTranslationButton(page: page) }
                if showsReload { BrowserReloadButton(model: model, style: style) }
                if showsPageMenu { pageMenu(style: style) }
            }
        }
        .fixedSize()
    }

    private func pageMenu(style: BrowserFieldButtonStyle) -> some View {
        Menu {
            BrowserLocationMenuItems(model: model, tab: tab)
        } label: {
            OrbitPageMenuSymbol()
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(style)
        .accessibilityLabel("Page Menu").help("Page Menu")
        .accessibilityAction(named: "Reload") { model.pages.reloadOrStop() }
    }
}

/// Safari's page menu symbol, three lines with the last one shorter, which SF Symbols doesn't have.
private struct OrbitPageMenuSymbol: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 2.75) {
            Capsule().frame(width: 12, height: 1.25)
            Capsule().frame(width: 12, height: 1.25)
            Capsule().frame(width: 8, height: 1.25)
        }
    }
}
