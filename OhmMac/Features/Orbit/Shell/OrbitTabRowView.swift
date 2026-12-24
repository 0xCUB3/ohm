import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Active Tab Drag Tracker

/// Decodes typed `BrowserTabDragItem` payloads from `NSPasteboard` and tracks whether
/// a tab drag session is currently in flight so edge-peek stays open and edge drop
/// overlays only intercept pointer events during a real tab drag.
@MainActor
@Observable
final class OrbitTabDragTracker {
    // MARK: - Static Variables

    static let shared = OrbitTabDragTracker()

    // MARK: - Variables

    private(set) var activeItem: BrowserTabDragItem?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?

    var isDragging: Bool { activeItem != nil }

    // MARK: - Initializers

    private init() {}

    // MARK: - Actions - Drag Lifecycle

    static func decodeItem(from pasteboard: NSPasteboard) -> BrowserTabDragItem? {
        let jsonType = UTType.json.identifier
        guard pasteboard.canReadItem(withDataConformingToTypes: [jsonType]) else { return nil }
        if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(jsonType)),
            let item = try? JSONDecoder().decode(BrowserTabDragItem.self, from: data)
        {
            return item
        }
        for pasteboardItem in pasteboard.pasteboardItems ?? [] {
            for type in pasteboardItem.types {
                guard let utType = UTType(type.rawValue), utType.conforms(to: .json),
                    let data = pasteboardItem.data(forType: type),
                    let item = try? JSONDecoder().decode(BrowserTabDragItem.self, from: data)
                else { continue }
                return item
            }
        }
        return nil
    }

    @discardableResult
    func beginDrag(_ item: BrowserTabDragItem) -> BrowserTabDragItem {
        activeItem = item
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseUp, .leftMouseDown, .rightMouseDown, .keyDown, .mouseMoved]
            ) { [weak self] event in
                let shouldEnd: Bool =
                    switch event.type {
                    case .leftMouseUp, .leftMouseDown, .rightMouseDown: true
                    case .keyDown: event.keyCode == 53
                    case .mouseMoved: NSEvent.pressedMouseButtons & 1 == 0
                    default: false
                    }
                if shouldEnd {
                    MainActor.assumeIsolated { self?.endDrag() }
                }
                return event
            }
        }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                MainActor.assumeIsolated { self?.endDrag() }
            }
        }
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.endDrag() }
            }
        }
        return item
    }

    func endDrag() {
        activeItem = nil
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

// MARK: - Topbar <-> Sidebar Tab Morph

extension View {
    @ViewBuilder
    fileprivate func orbitOptionalHelp(_ text: String?) -> some View {
        if let text {
            help(text)
        } else {
            self
        }
    }
}

// MARK: - Tab Audio Speaker

private struct OrbitTabAudioButton: View {
    let isMuted: Bool
    let action: () -> Void

    static func label(isMuted: Bool) -> LocalizedStringKey {
        isMuted ? "Unmute Tab" : "Mute Tab"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, cornerRadius: 4, showsHoverFill: true))
        .help(Self.label(isMuted: isMuted))
        .accessibilityLabel(Self.label(isMuted: isMuted))
    }
}

// MARK: - Shared Tab Cell Core

private struct OrbitTabCellContent: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.title == rhs.title
            && lhs.faviconIdentity == rhs.faviconIdentity
            && lhs.symbol == rhs.symbol
            && lhs.emojiIcon == rhs.emojiIcon
            && lhs.nativeView == rhs.nativeView
            && lhs.isStartPage == rhs.isStartPage
            && lhs.address == rhs.address
            && lhs.centered == rhs.centered
            && lhs.isLoading == rhs.isLoading
            && lhs.hasAudio == rhs.hasAudio
            && lhs.isHovered == rhs.isHovered
            && lhs.knownTitleWidth == rhs.knownTitleWidth
    }

    let tabID: UUID
    let tab: TabStateModel
    let favicons: FaviconAssets
    let title: String
    let faviconIdentity: BrowserFaviconPayloadIdentity?
    let symbol: String
    let emojiIcon: String?
    let nativeView: NativeView?
    let isStartPage: Bool
    let address: URL?
    let centered: Bool
    let isLoading: Bool
    let hasAudio: Bool
    let isHovered: Bool
    let knownTitleWidth: CGFloat?

    var body: some View {
        let iconSize = centered ? 16 : OrbitSidebarMetrics.iconSize
        HStack(spacing: centered ? 6 : OrbitSidebarMetrics.iconSpacing) {
            if nativeView == .ask {
                Image(systemName: "sparkles").frame(width: iconSize)
            } else {
                OrbitTabFaviconView(
                    tab: tab,
                    favicons: favicons,
                    size: iconSize,
                    cornerRadius: 4,
                    isLoading: isLoading
                )
            }
            OrbitFadingTitle(
                text: title,
                fadesForCloseButton: !centered && isHovered && !hasAudio,
                knownWidth: knownTitleWidth
            )
            .foregroundStyle(.primary)
        }
        // The icon and title keep together as the tab changes width, which each would follow on its own.
        .geometryGroup()
        // The close button shows in the first 23 points of a tab in the strip.
        .padding(.leading, centered ? 28 : OrbitSidebarMetrics.rowInset)
        .padding(.trailing, hasAudio ? 42 : (centered ? 28 : OrbitSidebarMetrics.rowInset))
    }
}

private struct OrbitTabCellView: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    var centered = false
    let isActive: Bool
    let isHovered: Bool
    var rowWidth: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = .infinity
    var maxHeight: CGFloat? = nil

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var isLoading: Bool {
        model.pages.residentPage(matching: assignment)?.showsLoading == true
    }

    private var engineBadge: EngineKind? {
        model.browser.core.state.engineBadge(forTab: tab.id)
    }

    private var audioSession: BrowserMediaSessionSnapshot? {
        guard let session = model.pages.mediaSession(matching: assignment),
            session.isAudible || session.isMuted
        else { return nil }
        return session
    }

    private var displayTitle: String {
        let resolved = tab.shownTitle(in: model.browser.core.state)
        return resolved.isEmpty ? String(localized: "Untitled") : resolved
    }

    // MARK: - Body

    var body: some View {
        let state = model.browser.core.state
        let favicons = state.favicons
        let audio = audioSession
        let title = displayTitle
        let badge = engineBadge
        let hasAudio = audio != nil
        let knownTitleWidth: CGFloat? = rowWidth.map {
            max(
                0,
                $0 - (centered ? 28 : OrbitSidebarMetrics.rowInset)
                    - (hasAudio ? 42 : (centered ? 28 : OrbitSidebarMetrics.rowInset))
                    - (centered ? 22 : OrbitSidebarMetrics.iconSize + OrbitSidebarMetrics.iconSpacing))
        }
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabCellContent(
                tabID: tab.id,
                tab: tab,
                favicons: favicons,
                title: title,
                faviconIdentity: favicons.icon(of: tab.id)?.identity,
                symbol: tab.symbol,
                emojiIcon: tab.emojiIcon,
                nativeView: tab.nativeView,
                isStartPage: tab.isStartPage,
                address: tab.address,
                centered: centered,
                isLoading: isLoading,
                hasAudio: hasAudio,
                isHovered: isHovered,
                knownTitleWidth: knownTitleWidth
            )
            .equatable()
            .frame(
                height: maxHeight == nil ? (centered ? OrbitTokens.controlHeight : OrbitSidebarMetrics.rowHeight) : nil
            )
            .frame(
                minWidth: minWidth, maxWidth: maxWidth, maxHeight: maxHeight, alignment: centered ? .center : .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OrbitTabActions.accessibilityLabel(title: title, engineBadge: badge))
        .orbitOptionalHelp(OrbitTabActions.engineHelp(title: title, engineBadge: badge))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityActions {
            if let audio {
                Button(OrbitTabAudioButton.label(isMuted: audio.isMuted)) {
                    model.pages.setMuted(!audio.isMuted, matching: assignment)
                }
            }
            Button("Close Tab") {
                OrbitTabActions.close(tab: tab, in: space, model: model)
            }
        }
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            )
        )
        .overlay(alignment: .trailing) {
            if let audio {
                OrbitTabAudioButton(isMuted: audio.isMuted) {
                    model.pages.setMuted(!audio.isMuted, matching: assignment)
                }
                .padding(.trailing, !centered && isHovered ? 25 : 5)
            }
        }
        .overlay(alignment: centered ? .leading : .trailing) {
            if isHovered {
                BrowserTabCloseButton(tab: tab, space: space, model: model, isShown: true)
                    .transition(.opacity)
            }
        }
        .contextMenu {
            OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: centered)
            if centered {
                Divider()
                BrowserCustomizeToolbarButton()
            }
        }
    }
}

/// Fades in where it always was, so nothing beside it moves, and shows a disc under the pointer.
struct BrowserTabCloseButton: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let isShown: Bool

    @State private var isHovered = false

    var body: some View {
        Button {
            OrbitTabActions.close(tab: tab, in: space, model: model)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .semibold))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(Style(isHovered: isHovered))
        .onHover { hovering in withAnimation(OrbitTokens.hoverFade) { isHovered = hovering } }
        .help("Close Tab")
        .accessibilityLabel("Close Tab")
        .padding(.horizontal, 5)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
    }

    private struct Style: ButtonStyle {
        let isHovered: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isHovered ? .primary : .secondary)
                .background(.primary.opacity(configuration.isPressed ? 0.2 : isHovered ? 0.1 : 0), in: Circle())
                .contentShape(Circle().inset(by: -3))
        }
    }
}

// MARK: - Unified Orbit Tab Row (Topbar & Sidebar)

/// Unified `30 pt` tab pill shared by Topbar and Sidebar.
///
/// Transparent when idle, soft translucent pill when active or hovered,
/// with close button revealed on hover.
struct OrbitTabRowView: View {
    // MARK: - Types

    /// Which way the tabs lie beside each other.
    enum LayoutMode {
        case topbar
        case sidebar

        var axis: Axis { self == .topbar ? .horizontal : .vertical }

        func dropEdge(for location: CGPoint, in size: CGSize) -> OrbitTabDropEdge {
            let extent = axis == .horizontal ? size.width : size.height
            return extent > 0 && (axis == .horizontal ? location.x : location.y) >= extent / 2 ? .after : .before
        }
    }

    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: LayoutMode
    let isActive: Bool
    var isPartOfActiveSplit: Bool = false
    /// Known width from the horizontal strip, eliminating per-row GeometryReader / onGeometryChange callbacks.
    var rowWidth: CGFloat? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var dropEdge: OrbitTabDropEdge?

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    private var dropSize: CGSize {
        if layoutMode == .topbar {
            return CGSize(width: rowWidth ?? 120, height: OrbitTokens.controlHeight)
        }
        return CGSize(width: 240, height: OrbitSidebarMetrics.rowHeight)
    }

    // MARK: - Body

    var body: some View {
        OrbitTabCellView(
            tab: tab,
            space: space,
            model: model,
            centered: layoutMode == .topbar,
            isActive: isActive,
            isHovered: isHovered,
            rowWidth: rowWidth,
            maxWidth: .infinity
        )
        .background {
            if isActive || isPartOfActiveSplit {
                // It shows and goes at once. Fading, it would stay behind as its row moves on.
                OrbitSelectedTabGround(layoutMode: layoutMode)
                    .transition(
                        .asymmetric(insertion: .identity, removal: .opacity.animation(.linear(duration: 0.01))))
            } else if layoutMode == .sidebar && isHovered {
                OrbitSidebarMetrics.rowShape.fill(.primary.opacity(0.07))
            }
        }
        .modifier(OrbitTabInsertionLine(axis: layoutMode.axis, edge: dropEdge))
        .onHover { hovering in
            withAnimation(OrbitTokens.hoverFade) { isHovered = hovering }
        }
        .onDrop(
            of: [.json],
            delegate: OrbitTabReorderDropDelegate(
                resolveEdge: { layoutMode.dropEdge(for: $0, in: dropSize) },
                canAccept: { $0.tabID != tab.id },
                activeEdge: $dropEdge,
                onDropItem: { item, edge in
                    guard item.tabID != tab.id else { return false }
                    let moved = withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                        commitDrop(of: item, edge: edge)
                    }
                    if moved { OrbitHaptics.alignment() }
                    return moved
                }
            )
        )
    }

    // MARK: - Actions - Drop Ordering

    @MainActor
    private func commitDrop(of item: BrowserTabDragItem, edge: OrbitTabDropEdge) -> Bool {
        if layoutMode == .sidebar, item.spaceAssignment == spaceAssignment, tab.placement.holdsFolders {
            let location: BrowserFolderLocation = tab.placement == .saved ? .saved : .current
            let anchor = sidebarAnchor(for: edge, dragging: item.tabID)
            return model.browser.fileTabs(
                [item.tabID],
                matching: spaceAssignment,
                into: tab.folderID,
                location: location,
                before: anchor.beforeTab,
                beforeFolderID: anchor.beforeFolder
            )
        }
        return model.browser.moveTab(
            item,
            to: tab.placement,
            folderID: tab.folderID,
            before: flatBeforeTabID(for: edge, dragging: item.tabID),
            matching: spaceAssignment
        )
    }

    @MainActor
    private func sidebarAnchor(for edge: OrbitTabDropEdge, dragging draggedTabID: UUID) -> (
        beforeTab: UUID?, beforeFolder: UUID?
    ) {
        guard edge == .after else { return (tab.id, nil) }
        let list = tab.folderID.map(space.sidebar.inside) ?? space.sidebar.section(tab.placement)
        let rows = list.rows
        guard let index = rows.firstIndex(where: { $0.id == tab.id || $0.members.contains(tab.id) }) else {
            return (nil, nil)
        }
        guard
            let next = rows[(index + 1)...].first(where: { row in
                row.kind.opensList || (row.id != draggedTabID && !row.members.contains(draggedTabID))
            })
        else { return (nil, nil) }
        return next.kind.opensList ? (nil, next.id) : (next.members.first ?? next.id, nil)
    }

    @MainActor
    private func flatBeforeTabID(for edge: OrbitTabDropEdge, dragging draggedTabID: UUID) -> UUID? {
        guard edge == .after else { return tab.id }
        let siblings = space.tabs.models.filter { $0.placement == tab.placement && $0.folderID == tab.folderID }
        guard let index = siblings.firstIndex(where: { $0.id == tab.id }) else { return nil }
        return siblings[(index + 1)...].first(where: { $0.id != draggedTabID })?.id
    }
}

private struct OrbitSelectedTabGround: View {
    let layoutMode: OrbitTabRowView.LayoutMode

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if layoutMode == .topbar {
            OrbitSelectedTabPill()
        } else {
            let isDark = colorScheme == .dark
            OrbitSidebarMetrics.rowShape
                .fill(.white.opacity(isDark ? 0.14 : 0.72))
                .shadow(color: .black.opacity(isDark ? 0.24 : 0.07), radius: 3, x: 0, y: 1)
                .overlay {
                    OrbitSidebarMetrics.rowShape
                        .strokeBorder(isDark ? .white.opacity(0.14) : .black.opacity(0.07), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
        }
    }
}

// MARK: - Tab Reorder Insertion Line & Trailing Drop Zone

enum OrbitTabDropEdge: Equatable {
    case before
    case after
}

/// Shows where a dragged tab goes among tabs that lie along `axis`.
struct OrbitTabInsertionLine: ViewModifier {
    let axis: Axis
    let edge: OrbitTabDropEdge?
    var gap: CGFloat = 2

    func body(content: Content) -> some View {
        let isHorizontal = axis == .horizontal
        let offset = edge == .after ? gap : -gap
        content.overlay(
            alignment: isHorizontal ? (edge == .after ? .trailing : .leading) : (edge == .after ? .bottom : .top)
        ) {
            if edge != nil {
                Capsule(style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: isHorizontal ? 2 : nil, height: isHorizontal ? nil : 2)
                    .offset(x: isHorizontal ? offset : 0, y: isHorizontal ? 0 : offset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Invisible trailing append drop target after the last tab in a Sidebar section
/// or Topbar strip.
struct OrbitTabTrailingDropZone: View {
    let axis: Axis
    let placement: TabPlacement
    let space: SpaceModel
    let model: BrowserRootModel
    let length: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropEdge: OrbitTabDropEdge?

    var body: some View {
        Color.clear
            .frame(
                width: axis == .horizontal ? length : nil,
                height: axis == .horizontal ? OrbitTokens.controlHeight : length
            )
            .contentShape(Rectangle())
            .modifier(OrbitTabInsertionLine(axis: axis, edge: dropEdge == nil ? nil : .before))
            .onDrop(
                of: [.json],
                delegate: OrbitTabReorderDropDelegate(
                    resolveEdge: { _ in .after },
                    canAccept: { _ in true },
                    activeEdge: $dropEdge,
                    onDropItem: { item, _ in
                        let moved = withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                            model.browser.moveTab(
                                item, to: placement, before: nil,
                                matching: BrowserSpaceRuntimeAssignment(space: space))
                        }
                        if moved { OrbitHaptics.alignment() }
                        return moved
                    }
                )
            )
            .accessibilityHidden(true)
    }
}

/// Pins stay outside the scrolling tab strip, including while a pin owns the address field.
struct OrbitPinnedTab: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let selected: Bool
    var isInTrack = false
    @State private var hovered = false
    @State private var dropEdge: OrbitTabDropEdge?

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            OrbitTabFaviconView(tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4)
                .frame(width: 34, height: 30)
                .background {
                    if selected && isInTrack {
                        OrbitSelectedTabPill()
                    } else {
                        Capsule().fill(.primary.opacity(selected ? 0.13 : hovered ? 0.07 : 0))
                    }
                }
                .contentShape(Rectangle())
        }
        .frame(width: 37)
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID))
        )
        .contextMenu {
            OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: true)
        }
        .modifier(OrbitTabInsertionLine(axis: .horizontal, edge: dropEdge, gap: 0))
        .onDrop(
            of: [.json],
            delegate: OrbitTabReorderDropDelegate(
                resolveEdge: { $0.x < 18.5 ? .before : .after },
                canAccept: { $0.tabID != tab.id },
                activeEdge: $dropEdge,
                onDropItem: { item, edge in
                    guard !model.spaceAccess.isLocked(space), item.tabID != tab.id else { return false }
                    let pins = space.shownPins.filter { $0.id != item.tabID }
                    guard let index = pins.firstIndex(where: { $0.id == tab.id }) else { return false }
                    let before = edge == .before ? tab.id : pins.dropFirst(index + 1).first?.id
                    return model.browser.moveTab(
                        item, to: .pinned, before: before, matching: BrowserSpaceRuntimeAssignment(space: space))
                }))
    }
}

private struct OrbitTabReorderDropDelegate: DropDelegate {
    let resolveEdge: (CGPoint) -> OrbitTabDropEdge?
    let canAccept: @MainActor (BrowserTabDragItem) -> Bool
    @Binding var activeEdge: OrbitTabDropEdge?
    let onDropItem: @MainActor (BrowserTabDragItem, OrbitTabDropEdge) -> Bool

    @MainActor
    private func validatedDragItem() -> BrowserTabDragItem? {
        guard
            let item = OrbitTabDragTracker.shared.activeItem
                ?? OrbitTabDragTracker.decodeItem(from: NSPasteboard(name: .drag)),
            canAccept(item)
        else { return nil }
        return item
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard info.hasItemsConforming(to: [.json]) else { return false }
        return MainActor.assumeIsolated { validatedDragItem() != nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let isValid = MainActor.assumeIsolated { validatedDragItem() != nil }
        let nextEdge = isValid ? resolveEdge(info.location) : nil
        if activeEdge != nextEdge { activeEdge = nextEdge }
        return DropProposal(operation: nextEdge != nil ? .move : .cancel)
    }

    func dropExited(info: DropInfo) {
        activeEdge = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let cachedEdge = activeEdge
        activeEdge = nil
        return MainActor.assumeIsolated {
            defer { OrbitTabDragTracker.shared.endDrag() }
            guard info.hasItemsConforming(to: [.json]),
                let item = validatedDragItem(),
                let targetEdge = resolveEdge(info.location) ?? cachedEdge
            else { return false }
            return onDropItem(item, targetEdge)
        }
    }
}

// MARK: - Inline Split-Tab Row (Sidebar & Topbar)

/// Renders 2 or more tabs belonging to the same split group inside a single row.
struct OrbitInlineSplitTabRowView: View {
    let members: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: OrbitTabRowView.LayoutMode
    let selectedTabID: UUID?

    private var containsSelected: Bool {
        guard let selectedTabID else { return false }
        return members.contains { $0.id == selectedTabID }
    }

    var body: some View {
        let shape =
            layoutMode == .sidebar
            ? OrbitSidebarMetrics.rowShape
            : RoundedRectangle(cornerRadius: OrbitTokens.controlHeight / 2, style: .continuous)
        HStack(spacing: 0) {
            ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                if index > 0 {
                    Divider()
                        .frame(height: 14)
                }

                OrbitSplitMemberCell(
                    tab: member,
                    space: space,
                    model: model,
                    layoutMode: layoutMode,
                    isActive: member.id == selectedTabID
                )
            }
        }
        .frame(height: layoutMode == .sidebar ? OrbitSidebarMetrics.rowHeight : OrbitTokens.controlHeight)
        .clipShape(shape)
        .background {
            if containsSelected {
                OrbitSelectedTabGround(layoutMode: layoutMode)
            } else if layoutMode == .topbar {
                shape
                    .fill(Color.primary.opacity(0.04))
                    .overlay {
                        shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5)
                    }
            }
        }
    }
}

private struct OrbitSplitMemberCell: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: OrbitTabRowView.LayoutMode
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        OrbitTabCellView(
            tab: tab,
            space: space,
            model: model,
            centered: layoutMode == .topbar,
            isActive: isActive,
            isHovered: isHovered,
            minWidth: layoutMode == .topbar ? 76 : nil,
            maxWidth: layoutMode == .topbar ? 132 : .infinity,
            maxHeight: .infinity
        )
        .background {
            if isHovered {
                Rectangle().fill(.quaternary)
            } else if isActive {
                // In the strip the card in use goes further the way the selected tab does.
                Rectangle().fill(
                    layoutMode == .topbar
                        ? (colorScheme == .dark ? .black.opacity(0.16) : .white.opacity(0.5))
                        : Color.primary.opacity(0.06))
            }
        }
        .onHover { hovering in
            withAnimation(OrbitTokens.hoverFade) { isHovered = hovering }
        }
    }
}

// MARK: - Native Tab Context Menu & Shared Actions

struct OrbitTabContextMenuContent: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    /// Whether the tabs lie beside each other rather than under each other.
    var isInStrip = false

    @Environment(\.browserMacWindows) private var windows

    private var isSpaceLocked: Bool {
        model.spaceAccess.isLocked(space)
    }

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    private var tabAssignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var residentPage: BrowserPage? {
        model.pages.residentPage(matching: tabAssignment)
    }

    private var audioSession: BrowserMediaSessionSnapshot? {
        guard let session = model.pages.mediaSession(matching: tabAssignment),
            session.isAudible || session.isMuted
        else { return nil }
        return session
    }

    private var tabURL: URL? {
        residentPage?.live.documentURL ?? tab.address
    }

    private var copiedLink: BrowserCopiedLink? {
        guard let url = tabURL else { return nil }
        let link = model.browser.core.linkToCopy(url, title: tab.displayTitle)
        return link.url == nil ? nil : link
    }

    private var moveDestinationSpaces: [SpaceModel] {
        guard !model.browser.isPrivateBrowsing else { return [] }
        return model.browser.spaceModels.filter { otherSpace in
            otherSpace.id != space.id
                && !model.browser.isDeleting(otherSpace.id)
                && !model.spaceAccess.isLocked(otherSpace)
                && model.browser.canMoveTab(
                    tab.id,
                    matching: spaceAssignment,
                    into: BrowserSpaceRuntimeAssignment(space: otherSpace)
                )
        }
    }

    private var canUnloadTab: Bool {
        tab.placement == .current
            && residentPage != nil
            && tab.id != model.browser.shownTab?.id
            && !model.browser.shownCards.contains(where: { $0.id == tab.id })
            && !model.pages.presentedTabIDsAcrossWindows.contains(tab.id)
    }

    private var adBlockAction: OrbitAdBlockAction? {
        OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: tabURL)
    }

    var body: some View {
        if !isSpaceLocked {
            Group {
                item("Reload", symbol: "arrow.clockwise") {
                    if let page = residentPage {
                        page.performReload(.standard)
                    } else {
                        model.browser.selectTab(tab.id)
                        model.pages.select()
                        model.pages.reload(.standard)
                    }
                }

                if let residentPage { BrowserEngineMenuRows(page: residentPage) }

                if let audioSession {
                    item(
                        OrbitTabAudioButton.label(isMuted: audioSession.isMuted),
                        symbol: audioSession.isMuted ? "speaker.wave.2" : "speaker.slash"
                    ) { model.pages.setMuted(!audioSession.isMuted, matching: tabAssignment) }
                }

                if let link = copiedLink {
                    item("Copy Link", symbol: "link") {
                        if BrowserPageLinkClipboard.copy(link) { model.chrome.showURLCopiedFeedback() }
                    }
                }

                Divider()

                splitMenuSection

                item("Duplicate", symbol: "plus.square.on.square") {
                    if model.browser.duplicateTab(tab.id, matching: spaceAssignment) != nil {
                        model.pages.reconcile()
                        model.pages.select()
                    }
                }

                if tab.placement != .pinned, !tab.isStartPage {
                    let isSaved = tab.placement == .saved
                    item(
                        isSaved ? "Move to Current Tabs" : "Save Tab",
                        symbol: isSaved ? "rectangle.stack" : "bookmark"
                    ) {
                        if model.browser.moveTab(tab.id, matching: spaceAssignment, to: isSaved ? .current : .saved) {
                            model.pages.select()
                        }
                    }
                }

                item(
                    tab.placement == .pinned ? "Unpin Tab" : "Pin Tab",
                    symbol: tab.placement == .pinned ? "pin.slash" : "pin"
                ) {
                    do {
                        _ = try model.browser.togglePin(tab.id)
                        model.pages.select()
                    } catch {
                        BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
                    }
                }

                moveToSpaceMenu
                moveToWindowButton
                arrangeMenu

                if let adBlockAction {
                    Divider()
                    Button(adBlockAction.title, systemImage: adBlockAction.systemImage) {
                        guard !isSpaceLocked else { return }
                        adBlockAction.perform(core: model.browser.core, pages: model.pages, targetPage: residentPage)
                    }
                }

                Divider()

                if canUnloadTab {
                    item("Unload Tab", symbol: "minus") {
                        if canUnloadTab { _ = model.pages.unloadPage(for: tab.id, matching: spaceAssignment) }
                    }
                }

                item("Close Tab", symbol: "xmark", role: .destructive) {
                    OrbitTabActions.close(tab: tab, in: space, model: model)
                }
                closeButton(
                    "Close Other Tabs", systemImage: "xmark.square",
                    tabs: OrbitTabActions.otherTabs(than: tab, in: space, model: model))
                closeButton(
                    isInStrip ? "Close Tabs to the Right" : "Close Tabs Below",
                    systemImage: isInStrip
                        ? "rectangle.trailinghalf.inset.filled.arrow.trailing" : "rectangle.bottomhalf.inset.filled",
                    tabs: OrbitTabActions.tabs(after: tab, in: space, model: model))
            }
            .labelStyle(.titleAndIcon)
        }
    }

    /// An item that does nothing once its Space locks, as the menu may still be open.
    private func item(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if !isSpaceLocked { action() } }
    }

    private func closeButton(
        _ title: LocalizedStringKey, systemImage: String, tabs: [TabStateModel]
    ) -> some View {
        item(title, symbol: systemImage, role: .destructive) {
            OrbitTabActions.close(tabs, keeping: tab, in: space, model: model)
        }
        .disabled(tabs.isEmpty)
    }

    @ViewBuilder
    private var moveToWindowButton: some View {
        if let windows, tab.placement == .current, !model.browser.isPrivateBrowsing {
            let neighbor = OrbitTabActions.neighbor(of: tab, in: space, model: model)
            item("Move Tab to New Window", symbol: "macwindow.badge.plus") {
                guard let neighbor else { return }
                // The window the tab leaves goes on with the one beside it.
                if tab.id == model.browser.shownTab?.id {
                    model.browser.selectTab(neighbor.id)
                    model.pages.select()
                }
                windows.openNewWindow(
                    moving: BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID),
                    from: model.browser.windowID)
            }
            .disabled(neighbor == nil)
        }
    }

    private var arrangeMenu: some View {
        Menu("Arrange Tabs By", systemImage: "arrow.up.arrow.down") {
            ForEach(TabArrangement.all, id: \.self) { arrangement in
                Button(arrangement.title, systemImage: arrangement.symbol) {
                    if !isSpaceLocked { model.browser.arrangeTabs(by: arrangement, matching: spaceAssignment) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .disabled(OrbitTabActions.openTabs(in: space, model: model).count < 2)
    }

    @ViewBuilder
    private var splitMenuSection: some View {
        if model.browser.canSplitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
            item("Open in Split", symbol: "rectangle.split.2x1") {
                if model.browser.splitTabWithSelectedTab(tab.id, matching: spaceAssignment) { model.pages.select() }
            }
        } else if tab.splitGroupID != nil {
            if model.browser.canMoveSplitMember(tab.id, by: -1, matching: spaceAssignment) {
                item("Move Left", symbol: "arrow.left") {
                    _ = model.browser.moveSplitMember(tab.id, by: -1, matching: spaceAssignment)
                }
            }
            if model.browser.canMoveSplitMember(tab.id, by: 1, matching: spaceAssignment) {
                item("Move Right", symbol: "arrow.right") {
                    _ = model.browser.moveSplitMember(tab.id, by: 1, matching: spaceAssignment)
                }
            }
            item("Remove from Split", symbol: "rectangle.split.2x1.slash") {
                if model.browser.removeTabFromSplit(tab.id, matching: spaceAssignment) { model.pages.select() }
            }
        }
    }

    @ViewBuilder
    private var moveToSpaceMenu: some View {
        let destinations = moveDestinationSpaces
        if !destinations.isEmpty {
            Menu("Move to Space", systemImage: "arrow.right.square") {
                ForEach(destinations) { otherSpace in
                    let symbol = otherSpace.settings.symbol
                    Button(otherSpace.settings.name, systemImage: symbol.isEmpty ? "circle.grid.2x2" : symbol) {
                        guard !isSpaceLocked, !model.spaceAccess.isLocked(otherSpace) else { return }
                        let destination = BrowserSpaceRuntimeAssignment(space: otherSpace)
                        if model.browser.moveTab(tab.id, matching: spaceAssignment, into: destination) {
                            model.pages.reconcile()
                            model.pages.select()
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }
}

@MainActor
enum OrbitTabActions {
    static func accessibilityLabel(title: String, engineBadge: EngineKind?) -> String {
        guard let engineBadge else { return title }
        return String(localized: "\(title), \(String(localized: engineBadge.title))")
    }

    static func engineHelp(title: String, engineBadge: EngineKind?) -> String? {
        guard let engineBadge else { return nil }
        return String(localized: "\(title) (\(String(localized: engineBadge.title)))")
    }

    /// The Space's open tabs in the order the strip and the sidebar list them, folders taken apart. A Start Page
    /// has a place only while it shows, after the others.
    static func openTabs(in space: SpaceModel, model: BrowserRootModel) -> [TabStateModel] {
        func tabs(in rows: [SidebarRow]) -> [TabStateModel] {
            rows.flatMap { row in
                row.kind.opensList
                    ? tabs(in: space.sidebar.inside(row.id).rows)
                    : (row.members.isEmpty ? [row.id] : row.members).compactMap(space.shownTab)
            }
        }
        let listed = tabs(in: space.sidebar.section(.current).rows)
        let ids = Set(listed.map(\.id))
        return listed + model.browser.shownCards.filter { $0.placement == .current && !ids.contains($0.id) }
    }

    /// Every open tab but `tab` and the ones split with it, which only go together.
    static func otherTabs(than tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) -> [TabStateModel] {
        openTabs(in: space, model: model).filter { !isTogether($0, tab) }
    }

    static func tabs(after tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) -> [TabStateModel] {
        let open = openTabs(in: space, model: model)
        guard let last = open.lastIndex(where: { isTogether($0, tab) }) else { return [] }
        return Array(open[(last + 1)...])
    }

    /// The tab beside `tab`, the next one first.
    static func neighbor(of tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) -> TabStateModel? {
        let open = openTabs(in: space, model: model)
        guard let index = open.firstIndex(where: { $0.id == tab.id }) else { return nil }
        return index + 1 < open.count ? open[index + 1] : index > 0 ? open[index - 1] : nil
    }

    private static func isTogether(_ tab: TabStateModel, _ other: TabStateModel) -> Bool {
        tab.id == other.id || (other.splitGroupID != nil && tab.splitGroupID == other.splitGroupID)
    }

    /// Closes `tabs` together, showing `kept` in place of one of them. A Start Page among them goes with that.
    static func close(
        _ tabs: [TabStateModel], keeping kept: TabStateModel, in space: SpaceModel, model: BrowserRootModel
    ) {
        guard !tabs.isEmpty else { return }
        if tabs.contains(where: { $0.id == model.browser.shownTab?.id }) { model.browser.selectTab(kept.id) }
        _ = model.browser.closeTabs(
            tabs.filter { !$0.isStartPage }.map(\.id), matching: BrowserSpaceRuntimeAssignment(space: space))
        model.pages.reconcile()
        model.pages.select()
    }

    static func close(tab: TabStateModel, in space: SpaceModel, model: BrowserRootModel) {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        if tab.placement.isDurable {
            if tab.nativeContent != nil {
                model.browser.dismissNativeTab(tab.id, matching: BrowserSpaceRuntimeAssignment(space: space))
                model.pages.select()
            } else if BrowserDurableTabCloseAction(browser: model.browser, spaceAccess: model.spaceAccess)
                .perform(assignment)
            {
                model.pages.select()
            }
        } else {
            let hadResidentPage = model.pages.residentPage(matching: assignment) != nil
            let closed = model.browser.closeTab(tab.id, in: space.id)
            if closed && !hadResidentPage {
                model.pages.reconcile()
                model.pages.select()
            }
        }
    }
}
