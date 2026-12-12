import AppKit
import SwiftUI

// MARK: - Self-Contained Favicon Cache & Renderer

/// Lightweight NSCache decoding raw favicon bytes from `FaviconAssets` without
/// coupling Orbit to legacy Ohm tab icon machinery.
@MainActor
private final class OrbitFaviconCache {
    static let shared = OrbitFaviconCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 256
    }

    func image(for icon: FaviconAssets.Image) -> NSImage? {
        let key = NSString(string: "\(icon.identity.hashValue):\(icon.data.count)")
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let decoded = NSImage(data: icon.data) else { return nil }
        cache.setObject(decoded, forKey: key)
        return decoded
    }
}

/// Crisp rounded-square favicon slot (`18×18 pt`, `4 pt` radius) with quiet
/// loading / Ask-running progress ring support.
struct OrbitTabFaviconView: View {
    let tab: TabStateModel
    let favicons: FaviconAssets
    var size: CGFloat = 18
    var cornerRadius: CGFloat = 4
    var isLoading: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if isLoading {
                OrbitQuietProgressRing(size: min(14, size - 2))
            } else if let icon = favicons.icon(of: tab.id),
                let nsImage = OrbitFaviconCache.shared.image(for: icon)
            {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            } else if let emoji = tab.emojiIcon {
                Text(verbatim: emoji)
                    .font(.system(size: size * 0.78))
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.68, weight: .medium))
                    .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var fallbackSymbol: String {
        switch tab.nativeView {
        case .ask?:
            return "sparkles"
        case .settings?:
            return "gearshape"
        case .gettingStarted?:
            return "compass.drawing"
        default:
            return "globe"
        }
    }
}

/// Quiet minimal progress ring rendered inside the favicon slot while a page
/// loads or an Ask tab is running.
struct OrbitQuietProgressRing: View {
    var size: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    @State private var isSpinning = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(OrbitTokens.secondaryInk(for: colorScheme).opacity(0.22), lineWidth: 1.5)
            Circle()
                .trim(from: 0.0, to: 0.32)
                .stroke(
                    OrbitTokens.primaryInk(for: colorScheme).opacity(0.72),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        }
    }
}

// MARK: - Unified Orbit Tab Pill (Topbar & Sidebar)

/// Unified `30 pt` tab pill shared by Topbar and Sidebar.
///
/// Strict Orbit restraint:
/// - 100% transparent when idle (zero border, zero box, zero fill).
/// - Soft translucent pill when active or hovered.
/// - `×` close button revealed ONLY on hover.
struct OrbitTabRowView: View {
    enum LayoutMode {
        case topbar
        case sidebar
    }

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: LayoutMode
    let isActive: Bool
    var isPartOfActiveSplit: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var isCloseHovered = false
    @State private var isDropTargeted = false

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    private var residentPage: BrowserPage? {
        model.pages.residentPage(matching: assignment)
    }

    private var isBusy: Bool {
        residentPage?.live.isLoading == true
    }

    private var displayTitle: String {
        let resolved = tab.shownTitle(in: model.browser.core.state)
        return resolved.isEmpty ? String(localized: "Untitled") : resolved
    }

    var body: some View {
        HStack(spacing: 7) {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: 18,
                cornerRadius: 4,
                isLoading: isBusy
            )

            Text(verbatim: displayTitle)
                .font(.system(size: 12.5, weight: isActive ? .medium : .regular))
                .foregroundStyle(
                    isActive || isHovered
                        ? OrbitTokens.primaryInk(for: colorScheme)
                        : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    if isHovered {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 14)
                            Color.clear
                                .frame(width: 16)
                        }
                    } else {
                        Color.black
                    }
                }
        }
        .padding(.leading, 7)
        .padding(.trailing, 8)
        .frame(height: OrbitTokens.controlHeight)
        .frame(
            minWidth: layoutMode == .topbar ? OrbitTokens.topbarTabMinWidth : nil,
            maxWidth: layoutMode == .topbar ? OrbitTokens.topbarTabMaxWidth : .infinity,
            alignment: .leading
        )
        .overlay(alignment: .trailing) {
            if isHovered {
                Button {
                    closeTab()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(
                            isCloseHovered
                                ? OrbitTokens.primaryInk(for: colorScheme)
                                : OrbitTokens.secondaryInk(for: colorScheme)
                        )
                        .frame(width: 18, height: 18)
                        .background {
                            if isCloseHovered {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(OrbitTokens.hoverFill(for: colorScheme))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 5)
                .onHover { isCloseHovered = $0 }
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                .accessibilityLabel("Close Tab")
            }
        }
        .background {
            if isActive || isPartOfActiveSplit {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(
                        isActive
                            ? OrbitTokens.activeTabFill(for: colorScheme)
                            : OrbitTokens.hoverFill(for: colorScheme)
                    )
                    .overlay {
                        if isActive {
                            RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                                .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                        }
                    }
            } else if isHovered || isDropTargeted {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous))
        .onTapGesture {
            selectTab()
        }
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) {
                isHovered = hovering
                if !hovering { isCloseHovered = false }
            }
        }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first,
                let draggedID = UUID(uuidString: raw),
                draggedID != tab.id
            else { return false }
            return model.browser.moveTab(
                draggedID,
                matching: spaceAssignment,
                to: tab.placement,
                folderID: tab.folderID,
                before: tab.id
            )
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: closeTab
            )
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(displayTitle)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private func selectTab() {
        model.browser.selectTab(tab.id)
        model.pages.select()
    }

    private func closeTab() {
        OrbitTabActions.close(tab: tab, in: space, model: model)
    }
}

// MARK: - Inline Split-Tab Row (Sidebar)

/// Renders 2 or 3 tabs belonging to the same split group inside a single `30 pt`
/// Sidebar row (`[fav] A  |  [fav] B`) separated by an ultra-fine `0.5 pt` hairline.
struct OrbitInlineSplitTabRowView: View {
    let members: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let tabsNamespace: Namespace.ID
    let selectedTabID: UUID?

    @Environment(\.colorScheme) private var colorScheme

    private var containsSelected: Bool {
        guard let selectedTabID else { return false }
        return members.contains { $0.id == selectedTabID }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                if index > 0 {
                    Rectangle()
                        .fill(OrbitTokens.hairlineDivider(for: colorScheme))
                        .frame(width: 0.5, height: 14)
                }

                OrbitSplitMemberCell(
                    tab: member,
                    space: space,
                    model: model,
                    isActive: member.id == selectedTabID
                )
            }
        }
        .frame(height: OrbitTokens.controlHeight)
        .background {
            if containsSelected {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(OrbitTokens.activeTabFill(for: colorScheme).opacity(0.65))
                    .overlay {
                        RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                            .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous))
    }
}

private struct OrbitSplitMemberCell: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var isLoading: Bool {
        model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    var body: some View {
        HStack(spacing: 5) {
            OrbitTabFaviconView(
                tab: tab,
                favicons: model.browser.core.state.favicons,
                size: 16,
                cornerRadius: 4,
                isLoading: isLoading
            )

            Text(verbatim: tab.shownTitle(in: model.browser.core.state))
                .font(.system(size: 12, weight: isActive ? .medium : .regular))
                .foregroundStyle(
                    isActive || isHovered
                        ? OrbitTokens.primaryInk(for: colorScheme)
                        : OrbitTokens.secondaryInk(for: colorScheme)
                )
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .mask {
                    if isHovered {
                        HStack(spacing: 0) {
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 12)
                            Color.clear
                                .frame(width: 14)
                        }
                    } else {
                        Color.black
                    }
                }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if isHovered {
                Button {
                    OrbitTabActions.close(tab: tab, in: space, model: model)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
            }
        }
        .background {
            if isHovered {
                OrbitTokens.hoverFill(for: colorScheme)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.browser.selectTab(tab.id)
            model.pages.select()
        }
        .onHover { hovering in
            withAnimation(OrbitTokens.microSpring) { isHovered = hovering }
        }
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
            )
        }
    }
}

// MARK: - Native Tab Context Menu & Shared Actions

struct OrbitTabContextMenuContent: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let onClose: () -> Void

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    private var tabAssignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var residentPage: BrowserPage? {
        model.pages.residentPage(matching: tabAssignment)
    }

    private var tabURL: URL? {
        residentPage?.live.documentURL ?? tab.address
    }

    private var adBlockAction: OrbitAdBlockAction? {
        OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: tabURL)
    }

    private var otherEngines: [EngineKind] {
        residentPage?.corePage.otherEngines ?? []
    }

    var body: some View {
        Button {
            if let page = residentPage {
                page.performReload(.standard)
            } else {
                model.browser.selectTab(tab.id)
                model.pages.select()
                model.pages.reload(.standard)
            }
        } label: {
            Label("Reload", systemImage: "arrow.clockwise")
        }

        if model.browser.canSplitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
            Button {
                if model.browser.splitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
                    model.pages.select()
                }
            } label: {
                Label("Open in Split", systemImage: "rectangle.split.2x1")
            }
        } else if tab.splitGroupID != nil {
            Button {
                if model.browser.removeTabFromSplit(tab.id, matching: spaceAssignment) {
                    model.pages.select()
                }
            } label: {
                Label("Remove from Split", systemImage: "rectangle.split.2x1.slash")
            }
        }

        Button {
            if model.browser.duplicateTab(tab.id, matching: spaceAssignment) != nil {
                model.pages.reconcile()
                model.pages.select()
            }
        } label: {
            Label("Duplicate", systemImage: "plus.square.on.square")
        }

        Button {
            do {
                _ = try model.browser.togglePin(tab.id)
                model.pages.select()
            } catch {
                BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
            }
        } label: {
            Label(
                tab.placement == .pinned ? "Unpin Favorite" : "Pin to Favorites",
                systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
            )
        }

        if let adBlockAction {
            Divider()
            Button {
                adBlockAction.perform(core: model.browser.core, pages: model.pages, targetPage: residentPage)
            } label: {
                Label(adBlockAction.title, systemImage: adBlockAction.systemImage)
            }
        }

        if !otherEngines.isEmpty, let page = residentPage {
            Divider()
            ForEach(otherEngines, id: \.self) { engine in
                Button {
                    page.corePage.move(to: engine)
                } label: {
                    Label("Switch Engine to \(String(localized: engine.title))", systemImage: "arrow.triangle.2.circlepath")
                }
            }
        }

        Divider()

        Button(role: .destructive, action: onClose) {
            Label("Close Tab", systemImage: "xmark")
        }
    }
}

@MainActor
enum OrbitTabActions {
    static func close(tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if tab.placement.isDurable {
            if tab.nativeContent != nil {
                model.browser.dismissNativeTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
                model.pages.select()
            } else if model.browser.performPageDismissal(of: [assignment], operation: {
                model.browser.closeDurableTab(assignment)
            }) {
                model.pages.select()
            }
        } else {
            _ = model.browser.closeTab(tab.id, in: space.id)
            model.pages.reconcile()
            model.pages.select()
        }
    }
}
