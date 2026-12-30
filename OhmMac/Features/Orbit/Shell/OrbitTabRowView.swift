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
    private static let decoder = JSONDecoder()

    // MARK: - Variables

    private(set) var activeItem: BrowserTabDragItem?
    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var cachedDrag: (changeCount: Int, item: BrowserTabDragItem)?
    /// What the drag pasteboard held when the last drag ended. It keeps that tab, which is no longer dragged.
    @ObservationIgnored private var endedChangeCount: Int?

    var isDragging: Bool { activeItem != nil }

    /// The tab being dragged, even when its drag began without `beginDrag`, and none once a drag has ended.
    var draggedItem: BrowserTabDragItem? {
        let pasteboard = NSPasteboard(name: .drag)
        return activeItem ?? (pasteboard.changeCount == endedChangeCount ? nil : item(on: pasteboard))
    }

    // MARK: - Initializers

    private init() {}

    // MARK: - Actions - Drag Lifecycle

    private static func decodeItem(from pasteboard: NSPasteboard) -> BrowserTabDragItem? {
        let jsonType = UTType.json.identifier
        guard pasteboard.canReadItem(withDataConformingToTypes: [jsonType]) else { return nil }
        func decode(_ data: Data?) -> BrowserTabDragItem? {
            data.flatMap { try? decoder.decode(BrowserTabDragItem.self, from: $0) }
        }
        if let item = decode(pasteboard.data(forType: NSPasteboard.PasteboardType(jsonType))) { return item }
        for pasteboardItem in pasteboard.pasteboardItems ?? [] {
            for type in pasteboardItem.types where UTType(type.rawValue)?.conforms(to: .json) == true {
                if let item = decode(pasteboardItem.data(forType: type)) { return item }
            }
        }
        return nil
    }

    /// The tab a live drag carries. A drop reads it here, as the mouse going up may have ended the drag already.
    func item(on pasteboard: NSPasteboard) -> BrowserTabDragItem? {
        let changeCount = pasteboard.changeCount
        if let cachedDrag, cachedDrag.changeCount == changeCount { return cachedDrag.item }
        cachedDrag = Self.decodeItem(from: pasteboard).map { (changeCount, $0) }
        return cachedDrag?.item
    }

    @discardableResult
    func beginDrag(_ item: BrowserTabDragItem) -> BrowserTabDragItem {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return item }
        if activeItem != item { activeItem = item }
        if localMonitor == nil {
            localMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseUp, .leftMouseDown, .rightMouseDown, .keyDown, .mouseMoved]
            ) { [weak self] event in
                let shouldEnd =
                    switch event.type {
                    case .leftMouseUp, .leftMouseDown, .rightMouseDown: true
                    case .keyDown: event.keyCode == 53
                    case .mouseMoved: NSEvent.pressedMouseButtons & 1 == 0
                    default: false
                    }
                if shouldEnd { MainActor.assumeIsolated { self?.endDrag() } }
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
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.endDrag() } }
        }
        return item
    }

    func endDrag() {
        endedChangeCount = NSPasteboard(name: .drag).changeCount
        if activeItem != nil { activeItem = nil }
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

// MARK: - Tab Audio Speaker

struct OrbitTabAudioButton: View {
    // MARK: - Variables

    let isMuted: Bool
    private let isBadge: Bool
    let action: () -> Void

    var title: LocalizedStringKey { isMuted ? "Unmute Tab" : "Mute Tab" }

    // MARK: - Initializers

    init?(pages: BrowserPagePool, matching assignment: BrowserTabRuntimeAssignment, isBadge: Bool = false) {
        guard let audio = pages.mediaSession(matching: assignment), audio.isAudible || audio.isMuted else { return nil }
        let muted = audio.isMuted
        isMuted = muted
        self.isBadge = isBadge
        action = { pages.setMuted(!muted, matching: assignment) }
    }

    // MARK: - Body

    var body: some View {
        let size: CGFloat = isBadge ? 15 : 18
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: isBadge ? 8 : 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
        .buttonStyle(
            OrbitPressButtonStyle(pressedScale: 0.92, cornerRadius: isBadge ? size / 2 : 4, showsHoverFill: true)
        )
        .background { if isBadge { Circle().fill(.background) } }
        .help(title).accessibilityLabel(title)
    }
}

// MARK: - Shared Tab Cell Core

private struct OrbitTabCellContent: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabID == rhs.tabID && lhs.title == rhs.title && lhs.faviconIdentity == rhs.faviconIdentity
            && lhs.symbol == rhs.symbol && lhs.emojiIcon == rhs.emojiIcon && lhs.nativeView == rhs.nativeView
            && lhs.isStartPage == rhs.isStartPage && lhs.address == rhs.address && lhs.centered == rhs.centered
            && lhs.isLoading == rhs.isLoading && lhs.hasAudio == rhs.hasAudio && lhs.isHovered == rhs.isHovered
            && lhs.leadingPadding == rhs.leadingPadding && lhs.trailingPadding == rhs.trailingPadding
            && lhs.knownTitleWidth == rhs.knownTitleWidth
    }

    /// The least room a title in the strip reads in. A tab with less shows its icon alone.
    private static let minimumTitleWidth: CGFloat = 28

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
    let leadingPadding: CGFloat
    let trailingPadding: CGFloat
    let knownTitleWidth: CGFloat?

    var body: some View {
        let iconSize = centered ? 16 : OrbitSidebarMetrics.iconSize
        let showsTitle = !centered || knownTitleWidth.map { $0 >= Self.minimumTitleWidth } ?? true
        HStack(spacing: centered ? 6 : OrbitSidebarMetrics.iconSpacing) {
            if nativeView == .ask {
                Image(systemName: "sparkles").frame(width: iconSize)
            } else {
                OrbitTabFaviconView(tab: tab, favicons: favicons, size: iconSize, cornerRadius: 4, isLoading: isLoading)
            }
            if showsTitle {
                OrbitFadingTitle(
                    text: title, fadesForCloseButton: !centered && isHovered && !hasAudio, knownWidth: knownTitleWidth
                )
                .foregroundStyle(.primary)
            }
        }
        // The icon and title keep together as the tab changes width, which each would follow on its own.
        .geometryGroup()
        // When a centered tab drops its title to show only its favicon, center the icon without empty close gutters,
        // while keeping the leading gutter when a hovered audio tab shows both the close button and speaker icon.
        .padding(.leading, showsTitle || (hasAudio && isHovered) ? leadingPadding : 0)
        .padding(.trailing, showsTitle ? trailingPadding : (hasAudio ? trailingPadding : 0))
    }
}

private struct OrbitTabCellView: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    var centered = false
    let isActive: Bool
    let isHovered: Bool
    var isSplitMember = false
    var rowWidth: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = .infinity
    var maxHeight: CGFloat? = nil

    var body: some View {
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let state = model.browser.core.state
        let favicons = state.favicons
        let audio = OrbitTabAudioButton(pages: model.pages, matching: assignment)
        let isLoading = model.pages.residentPage(matching: assignment)?.showsLoading == true
        let resolvedTitle = tab.shownTitle(in: state)
        let title = resolvedTitle.isEmpty ? String(localized: "Untitled") : resolvedTitle
        let dragItem = BrowserTabDragItem(
            tabID: assignment.tabID, spaceID: assignment.spaceID, profileID: assignment.profileID)
        let badge = state.engineBadge(forTab: tab.id)
        let hasAudio = audio != nil
        let showsClose = isHovered || (!centered && isActive && !isSplitMember)
        let padding = Self.horizontalPadding(
            centered: centered, hasAudio: hasAudio, isHovered: showsClose, rowWidth: rowWidth)
        let knownTitleWidth: CGFloat? = rowWidth.map {
            max(
                0,
                $0 - padding.leading - padding.trailing
                    - (centered ? 22 : OrbitSidebarMetrics.iconSize + OrbitSidebarMetrics.iconSpacing))
        }
        Button {
            OrbitTabActions.select(tab: tab, model: model)
        } label: {
            OrbitTabCellContent(
                tabID: tab.id, tab: tab, favicons: favicons, title: title,
                faviconIdentity: favicons.icon(of: tab.id)?.identity, symbol: tab.symbol, emojiIcon: tab.emojiIcon,
                nativeView: tab.nativeView, isStartPage: tab.isStartPage, address: tab.address, centered: centered,
                isLoading: isLoading, hasAudio: hasAudio, isHovered: isHovered,
                leadingPadding: padding.leading, trailingPadding: padding.trailing,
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
        .help(OrbitTabActions.tooltip(title: title, engineBadge: badge))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityActions {
            if let audio { Button(audio.title, action: audio.action) }
            Button("Close Tab") { OrbitTabActions.close(tab: tab, in: space, model: model) }
        }
        .draggable(OrbitTabDragTracker.shared.beginDrag(dragItem))
        .overlay(alignment: .trailing) {
            if let audio { audio.padding(.trailing, !centered && showsClose ? 31 : 5) }
        }
        .overlay(alignment: centered ? .leading : .trailing) {
            if showsClose {
                BrowserTabCloseButton(
                    tab: tab, space: space, model: model,
                    height: centered ? OrbitTokens.controlHeight : OrbitSidebarMetrics.rowHeight
                ).transition(.opacity)
            }
        }
        .contextMenu {
            Group {
                OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: centered)
                if centered {
                    Divider()
                    BrowserToolbarMenuItems()
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .orbitMiddleClick(isEnabled: tab.placement != .pinned) {
            OrbitTabActions.close(tab: tab, in: space, model: model)
        }
    }

    private static func horizontalPadding(
        centered: Bool, hasAudio: Bool, isHovered: Bool, rowWidth: CGFloat?
    ) -> (leading: CGFloat, trailing: CGFloat) {
        guard centered else {
            let trailing: CGFloat = isHovered ? (hasAudio ? 54 : 32) : (hasAudio ? 28 : OrbitSidebarMetrics.rowInset)
            return (OrbitSidebarMetrics.rowInset, trailing)
        }
        // Keep the full 28pt close-button gutter on roomy tabs while letting narrower tabs and split cells use their
        // horizontal slack instead of fading short titles early.
        let side = min(28, max(10, (rowWidth ?? 200) * 0.14))
        let leading = isHovered ? max(side, 29) : side
        let trailing = hasAudio ? 42 : side
        return (leading, trailing)
    }
}

/// Hears a middle click on the tab it lies over, and leaves every other event to the tab.
private struct OrbitMiddleClickArea: NSViewRepresentable {
    // MARK: - Types

    final class ClickView: NSView {
        private static let events: Set<NSEvent.EventType> = [.otherMouseDown, .otherMouseDragged, .otherMouseUp]
        private static let middleButton = 2
        var action: @MainActor () -> Void = {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, Self.events.contains(event.type),
                event.buttonNumber == Self.middleButton
            else { return nil }
            return super.hitTest(point)
        }

        /// Takes the press, so that its release comes here too.
        override func otherMouseDown(with event: NSEvent) {}

        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == Self.middleButton,
                bounds.contains(convert(event.locationInWindow, from: nil))
            else { return }
            action()
        }
    }

    // MARK: - Variables

    let action: @MainActor () -> Void

    // MARK: - Actions

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) { view.action = action }
}

extension View {
    func orbitMiddleClick(isEnabled: Bool, perform action: @escaping @MainActor () -> Void) -> some View {
        overlay { if isEnabled { OrbitMiddleClickArea(action: action).accessibilityHidden(true) } }
    }
}

/// Fades in where it always was, so nothing beside it moves, and shows a disc under the pointer.
struct BrowserTabCloseButton: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let height: CGFloat

    var body: some View {
        Button {
            OrbitTabActions.close(tab: tab, in: space, model: model)
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(BrowserFieldButtonStyle(symbolSize: 10))
        .help("Close Tab").accessibilityLabel("Close Tab")
        .padding(.horizontal, (height - 24) / 2)
    }
}

// MARK: - Unified Orbit Tab Row (Topbar & Sidebar)

/// Unified `30 pt` tab pill shared by Topbar and Sidebar.
/// Transparent when idle, soft translucent pill when active or hovered, with close button revealed on hover.
struct OrbitTabRowView: View {
    // MARK: - Types

    /// Which way the tabs lie beside each other.
    enum LayoutMode {
        case topbar
        case sidebar

        var axis: Axis { self == .topbar ? .horizontal : .vertical }

        var rowHeight: CGFloat { self == .topbar ? OrbitTokens.controlHeight : OrbitSidebarMetrics.rowHeight }
    }

    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: LayoutMode
    let isActive: Bool
    var isPartOfActiveSplit = false
    /// Known width from the horizontal strip, eliminating per-row GeometryReader / onGeometryChange callbacks.
    var rowWidth: CGFloat? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    // MARK: - Body

    var body: some View {
        OrbitTabCellView(
            tab: tab, space: space, model: model, centered: layoutMode == .topbar,
            isActive: isActive, isHovered: isHovered, rowWidth: rowWidth, maxWidth: .infinity
        )
        .background {
            if isActive || isPartOfActiveSplit {
                // It shows and goes at once. Fading, it would stay behind as its row moves on.
                OrbitTabGround(layoutMode: layoutMode)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.linear(duration: 0.01))))
            } else if isHovered {
                OrbitTabGround(layoutMode: layoutMode, state: .hovered)
            }
        }
        .onHover { hovering in
            withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                isHovered = hovering
            }
        }
        .orbitTabRowDrop([tab], in: space, model: model, layoutMode: layoutMode, width: rowWidth)
    }
}

/// What lies under a selected or hovered tab: a capsule in a strip, a row in the sidebar.
private struct OrbitTabGround: View {
    let layoutMode: OrbitTabRowView.LayoutMode
    var state = OrbitRowGround.State.selected

    var body: some View {
        if layoutMode == .sidebar {
            OrbitRowGround(state: state, radius: OrbitSidebarMetrics.rowRadius)
        } else if state == .selected {
            OrbitSelectedTabPill()
        } else {
            Capsule().fill(.primary.opacity(0.07))
        }
    }
}

// MARK: - Tab Drops

/// Where a dragged tab goes on the row, pill or folder under it.
enum OrbitTabDropZone {
    case before
    case split
    case into
    case after
}

/// Takes a dragged tab beside its content or, over the middle half, onto it, and shows which.
struct OrbitTabDropTarget: ViewModifier, DropDelegate {
    // MARK: - Variables

    @Binding var zone: OrbitTabDropZone?
    let axis: Axis
    /// The content's length along `axis`.
    let extent: CGFloat
    var gap: CGFloat = 2
    var canAccept: (BrowserTabDragItem) -> Bool = { _ in true }
    /// What the middle does with a tab. Without an answer it goes to the nearer side.
    var middle: (BrowserTabDragItem) -> OrbitTabDropZone? = { _ in nil }
    let onDropItem: (BrowserTabDragItem, OrbitTabDropZone) -> Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // MARK: - Body

    func body(content: Content) -> some View {
        let isHorizontal = axis == .horizontal
        let offset = zone == .after ? gap : -gap
        content
            .overlay(
                alignment: isHorizontal ? (zone == .after ? .trailing : .leading) : (zone == .after ? .bottom : .top)
            ) {
                if zone == .before || zone == .after {
                    Capsule(style: .continuous).fill(Color.accentColor)
                        .frame(width: isHorizontal ? 2 : nil, height: isHorizontal ? nil : 2)
                        .offset(x: isHorizontal ? offset : 0, y: isHorizontal ? 0 : offset)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .overlay { if zone == .split || zone == .into { OrbitDropHighlight(shape: Capsule()) } }
            .onDrop(of: [.json], delegate: self)
    }

    // MARK: - Actions - Dropping

    private func target(at location: CGPoint) -> (item: BrowserTabDragItem, zone: OrbitTabDropZone)? {
        let tracker = OrbitTabDragTracker.shared
        guard let item = tracker.activeItem ?? tracker.item(on: NSPasteboard(name: .drag)), canAccept(item)
        else { return nil }
        let position = axis == .horizontal ? location.x : location.y
        if (0.25...0.75).contains(position / extent), let middle = middle(item) { return (item, middle) }
        return (item, position < extent / 2 ? .before : .after)
    }

    func validateDrop(info: DropInfo) -> Bool { target(at: info.location) != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let next = target(at: info.location)?.zone
        if zone != next { zone = next }
        return DropProposal(operation: next == nil ? .cancel : .move)
    }

    func dropExited(info: DropInfo) { zone = nil }

    func performDrop(info: DropInfo) -> Bool {
        defer { OrbitTabDragTracker.shared.endDrag() }
        zone = nil
        guard let target = target(at: info.location),
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring, { onDropItem(target.item, target.zone) })
        else { return false }
        OrbitHaptics.alignment()
        return true
    }
}

/// The accent tint and ring over what a dragged tab would join.
struct OrbitDropHighlight<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        shape.fill(Color.accentColor.opacity(0.14))
            .overlay { shape.strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5) }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Orders a dragged tab beside the tab or split that `members` show, or joins it to them.
private struct OrbitTabRowDrop: ViewModifier {
    // MARK: - Variables

    let members: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    let axis: Axis
    let extent: CGFloat
    let gap: CGFloat
    let splits: Bool

    @State private var zone: OrbitTabDropZone?

    // MARK: - Body

    func body(content: Content) -> some View {
        content.modifier(
            OrbitTabDropTarget(
                zone: $zone, axis: axis, extent: extent, gap: gap,
                canAccept: { item in
                    !model.spaceAccess.isLocked(space)
                        && members.allSatisfy { $0.id != item.tabID && $0.placement.isPersons }
                },
                middle: { item in
                    splits && members.first.map { model.browser.canJoinSplit(item, joining: $0.id) } == true
                        ? .split : nil
                },
                onDropItem: drop))
    }

    // MARK: - Actions - Dropping

    private func drop(_ item: BrowserTabDragItem, in zone: OrbitTabDropZone) -> Bool {
        guard let first = members.first, let last = members.last else { return false }
        if zone == .split {
            guard model.browser.addTabToSplit(item, joining: first.id, at: nil) else { return false }
            model.pages.select()
            return true
        }
        let assignment = BrowserSpaceRuntimeAssignment(space: space)
        let (placement, folderID) = (first.placement, first.folderID)
        if axis == .vertical, item.spaceAssignment == assignment, placement.holdsFolders {
            let list = folderID.map(space.sidebar.inside) ?? space.sidebar.section(placement)
            let next = zone == .before ? (first.id, nil) : list.placement(after: last.id, moving: item.tabID)
            return model.browser.fileTabs(
                [item.tabID], matching: assignment, into: folderID,
                location: placement == .saved ? .saved : .current, before: next.0, beforeFolderID: next.1)
        }
        let siblings =
            placement == .pinned
            ? space.shownPins
            : space.tabs.models.filter { $0.placement == placement && $0.folderID == folderID }
        let next = siblings.drop { $0.id != last.id }.dropFirst().first { $0.id != item.tabID }
        // An open Start Page shows after the other tabs, wherever it is among them.
        let before = first.isStartPage && placement == .current ? nil : zone == .before ? first.id : next?.id
        return model.browser.moveTab(item, to: placement, folderID: folderID, before: before, matching: assignment)
    }
}

extension View {
    /// A strip clips its tabs, so its insertion line lies inside them.
    func orbitTabRowDrop(
        _ members: [TabStateModel], in space: SpaceModel, model: BrowserRootModel,
        layoutMode: OrbitTabRowView.LayoutMode, width: CGFloat?
    ) -> some View {
        modifier(
            OrbitTabRowDrop(
                members: members, space: space, model: model, axis: layoutMode.axis,
                extent: layoutMode == .topbar ? width ?? 120 : layoutMode.rowHeight,
                gap: layoutMode == .topbar ? 0 : 2, splits: true))
    }

    /// Pins only change places, as a split would open copies of them.
    func orbitPinDrop(
        _ pin: TabStateModel, in space: SpaceModel, model: BrowserRootModel, width: CGFloat, gap: CGFloat = 0
    ) -> some View {
        modifier(
            OrbitTabRowDrop(
                members: [pin], space: space, model: model, axis: .horizontal, extent: width, gap: gap, splits: false))
    }
}

/// Invisible trailing append drop target after the last tab in a Sidebar section or Topbar strip.
struct OrbitTabTrailingDropZone: View {
    let axis: Axis
    let placement: TabPlacement
    let space: SpaceModel
    let model: BrowserRootModel
    let length: CGFloat

    @State private var zone: OrbitTabDropZone?

    var body: some View {
        Color.clear
            .frame(
                width: axis == .horizontal ? length : nil,
                height: axis == .horizontal ? OrbitTokens.controlHeight : length
            )
            .contentShape(Rectangle())
            .modifier(
                OrbitTabDropTarget(zone: $zone, axis: axis, extent: .infinity) { item, _ in
                    model.browser.moveTab(
                        item, to: placement, before: nil, matching: BrowserSpaceRuntimeAssignment(space: space))
                }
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
    /// Whether it stands before its own address, on the ground the two share.
    var isOpen = false
    @State private var hovered = false

    var body: some View {
        let title = tab.shownTitle(in: model.browser.core.state)
        let assignment = BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        let dragItem = BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
        Button {
            OrbitTabActions.select(tab: tab, model: model)
        } label: {
            OrbitTabFaviconView(
                tab: tab, favicons: model.browser.core.state.favicons, size: 16, cornerRadius: 4,
                isLoading: model.pages.residentPage(matching: assignment)?.showsLoading == true, isPinned: true
            )
            .frame(width: 34, height: 30)
            .background {
                if selected && !isOpen {
                    OrbitSelectedTabPill()
                } else {
                    Capsule().fill(.primary.opacity(hovered && !isOpen ? 0.07 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .frame(width: 37).buttonStyle(.plain).onHover { hovered = $0 }
        .help(title).accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
        .draggable(OrbitTabDragTracker.shared.beginDrag(dragItem))
        .overlay(alignment: .bottomTrailing) {
            // An open pin already has a speaker in its address pill.
            if !isOpen, let audio = OrbitTabAudioButton(pages: model.pages, matching: assignment, isBadge: true) {
                audio.padding(.trailing, 3).padding(.bottom, 2)
            }
        }
        .contextMenu { OrbitTabContextMenuContent(tab: tab, space: space, model: model, isInStrip: true) }
        .orbitPinDrop(tab, in: space, model: model, width: 37)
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
    var rowWidth: CGFloat? = nil

    var body: some View {
        let shape = Capsule()
        let firstID = members.first?.id
        let memberRowWidth: CGFloat? = rowWidth.map {
            max(0, ($0 - CGFloat(max(0, members.count - 1))) / CGFloat(max(1, members.count)))
        }
        HStack(spacing: 0) {
            ForEach(members) { member in
                if member.id != firstID { Divider().frame(height: 14) }
                OrbitSplitMemberCell(
                    tab: member, space: space, model: model, layoutMode: layoutMode,
                    isActive: member.id == selectedTabID, rowWidth: memberRowWidth)
            }
        }
        .frame(height: layoutMode.rowHeight)
        .clipShape(shape)
        .background {
            if let selectedTabID, members.contains(where: { $0.id == selectedTabID }) {
                OrbitTabGround(layoutMode: layoutMode)
            } else if layoutMode == .topbar {
                shape.fill(Color.primary.opacity(0.04))
                    .overlay { shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 0.5) }
            }
        }
        .orbitTabRowDrop(members, in: space, model: model, layoutMode: layoutMode, width: rowWidth)
    }
}

private struct OrbitSplitMemberCell: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: OrbitTabRowView.LayoutMode
    let isActive: Bool
    var rowWidth: CGFloat? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        OrbitTabCellView(
            tab: tab, space: space, model: model, centered: layoutMode == .topbar, isActive: isActive,
            isHovered: isHovered, isSplitMember: true, rowWidth: rowWidth, maxWidth: .infinity, maxHeight: .infinity
        )
        .background {
            if isActive {
                Rectangle().fill(
                    OrbitSelectedTabPill.splitActiveFill(for: colorScheme, isTopbar: layoutMode == .topbar))
            } else if isHovered {
                Rectangle().fill(OrbitTokens.hoverFill(for: colorScheme))
            }
        }
        .onHover { hovering in withAnimation(OrbitTokens.hoverFade) { isHovered = hovering } }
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

    private var isSpaceLocked: Bool { model.spaceAccess.isLocked(space) }
    private var spaceAssignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }

    var body: some View {
        if !isSpaceLocked {
            let tabAssignment = BrowserTabRuntimeAssignment(
                tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            let residentPage = model.pages.residentPage(matching: tabAssignment)
            let audio = OrbitTabAudioButton(pages: model.pages, matching: tabAssignment)
            let tabURL = residentPage?.live.documentURL ?? tab.address
            let copiedLink = tabURL.flatMap { url -> BrowserCopiedLink? in
                let link = model.browser.core.linkToCopy(url, title: tab.displayTitle)
                return link.url == nil ? nil : link
            }
            let canUnloadTab =
                tab.placement == .current && residentPage != nil && tab.id != model.browser.shownTab?.id
                && !model.browser.shownCards.contains(where: { $0.id == tab.id })
                && !model.pages.presentedTabIDsAcrossWindows.contains(tab.id)
            let adBlockAction = OrbitAdBlockAction(core: model.browser.core, spaceID: space.id, url: tabURL)
            let openTabs = OrbitTabActions.openTabs(in: space, browser: model.browser)
            Group {
                item("Reload", symbol: "arrow.clockwise") {
                    if let page = residentPage {
                        page.performReload(.standard)
                    } else {
                        OrbitTabActions.select(tab: tab, model: model)
                        model.pages.reload(.standard)
                    }
                }
                if let residentPage { BrowserEngineMenuRows(page: residentPage) }
                if let audio {
                    item(audio.title, symbol: audio.isMuted ? "speaker.wave.2" : "speaker.slash", action: audio.action)
                }
                if let link = copiedLink {
                    item("Copy Link", symbol: "link") {
                        if BrowserPageLinkClipboard.copy(link) { model.chrome.showURLCopiedFeedback() }
                    }
                }
                Divider()
                splitMenuSection
                item("Duplicate", symbol: "plus.square.on.square") {
                    if model.browser.duplicateTab(tab.id, matching: spaceAssignment) != nil { reconcileAndSelect() }
                }
                if tab.placement != .pinned, !tab.isStartPage {
                    let isSaved = tab.placement == .saved
                    item(
                        isSaved ? "Move to Current Tabs" : "Save Tab", symbol: isSaved ? "rectangle.stack" : "bookmark"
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
                moveToWindowButton(openTabs: openTabs)
                arrangeMenu(openTabs: openTabs)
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
                    "Close Other Tabs", symbol: "xmark.square", tabs: OrbitTabActions.otherTabs(than: tab, in: openTabs)
                )
                closeButton(
                    isInStrip ? "Close Tabs to the Right" : "Close Tabs Below",
                    symbol: isInStrip
                        ? "rectangle.trailinghalf.inset.filled.arrow.trailing" : "rectangle.bottomhalf.inset.filled",
                    tabs: OrbitTabActions.tabs(after: tab, in: openTabs))
            }
            .labelStyle(.titleAndIcon)
        }
    }

    private func reconcileAndSelect() {
        model.pages.reconcile()
        model.pages.select()
    }

    /// An item that does nothing once its Space locks, as the menu may still be open.
    private func item(
        _ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void
    ) -> some View {
        Button(title, systemImage: symbol, role: role) { if !isSpaceLocked { action() } }
    }

    private func closeButton(_ title: LocalizedStringKey, symbol: String, tabs: [TabStateModel]) -> some View {
        item(title, symbol: symbol, role: .destructive) {
            OrbitTabActions.close(tabs, keeping: tab, in: space, model: model)
        }
        .disabled(tabs.isEmpty)
    }

    @ViewBuilder
    private func moveToWindowButton(openTabs: [TabStateModel]) -> some View {
        if let move = OrbitTabWindowMove(
            tab: tab, space: space, openTabs: openTabs, browser: model.browser, pages: model.pages, windows: windows)
        {
            item("Move Tab to New Window", symbol: "macwindow.badge.plus", action: move.perform)
                .disabled(!move.isAvailable)
        }
    }

    private func arrangeMenu(openTabs: [TabStateModel]) -> some View {
        Menu("Arrange Tabs By", systemImage: "arrow.up.arrow.down") {
            ForEach(TabArrangement.all, id: \.self) { arrangement in
                Button(arrangement.title, systemImage: arrangement.symbol) {
                    if !isSpaceLocked { model.browser.arrangeTabs(by: arrangement, matching: spaceAssignment) }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .disabled(openTabs.count < 2)
    }

    @ViewBuilder
    private var splitMenuSection: some View {
        if model.browser.canSplitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
            item("Open in Split", symbol: "rectangle.split.2x1") {
                if model.browser.splitTabWithSelectedTab(tab.id, matching: spaceAssignment) { model.pages.select() }
            }
        } else if tab.splitGroupID != nil {
            OrbitSplitMenuItems(tab: tab, space: space, model: model)
        }
    }

    @ViewBuilder
    private var moveToSpaceMenu: some View {
        let destinations =
            model.browser.isPrivateBrowsing
            ? []
            : model.browser.spaceModels.filter { other in
                other.id != space.id && !model.browser.isDeleting(other.id) && !model.spaceAccess.isLocked(other)
                    && model.browser.canMoveTab(
                        tab.id, matching: spaceAssignment, into: BrowserSpaceRuntimeAssignment(space: other))
            }
        if !destinations.isEmpty {
            Menu("Move to Space", systemImage: "arrow.right.square") {
                ForEach(destinations) { otherSpace in
                    let symbol = otherSpace.settings.symbol
                    Button(otherSpace.settings.name, systemImage: symbol.isEmpty ? "circle.grid.2x2" : symbol) {
                        guard !isSpaceLocked, !model.spaceAccess.isLocked(otherSpace) else { return }
                        if model.browser.moveTab(
                            tab.id, matching: spaceAssignment, into: BrowserSpaceRuntimeAssignment(space: otherSpace))
                        {
                            reconcileAndSelect()
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
    }
}

// MARK: - Shared Split View Menu Items

struct OrbitSplitMenuItems: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    var memberCount: Int? = nil

    private var assignment: BrowserSpaceRuntimeAssignment { BrowserSpaceRuntimeAssignment(space: space) }
    private var isSpaceLocked: Bool { model.spaceAccess.isLocked(space) }

    private var splitMemberCount: Int {
        if let memberCount { return memberCount }
        guard let groupID = tab.splitGroupID else { return 0 }
        return space.tabs.models.reduce(into: 0) { count, candidate in
            if candidate.splitGroupID == groupID { count += 1 }
        }
    }

    // MARK: - Body

    var body: some View {
        let canMoveLeft = model.browser.canMoveSplitMember(tab.id, by: -1, matching: assignment)
        let canMoveRight = model.browser.canMoveSplitMember(tab.id, by: 1, matching: assignment)
        Group {
            if splitMemberCount == 2, canMoveLeft || canMoveRight {
                Button("Swap Panes", systemImage: "arrow.left.arrow.right") {
                    move(by: canMoveRight ? 1 : -1)
                }
            } else {
                if canMoveLeft {
                    Button("Move Left", systemImage: "arrow.left") {
                        move(by: -1)
                    }
                }
                if canMoveRight {
                    Button("Move Right", systemImage: "arrow.right") {
                        move(by: 1)
                    }
                }
            }
            Button("Remove from Split", systemImage: "minus.rectangle") {
                guard !isSpaceLocked else { return }
                if model.browser.removeTabFromSplit(tab.id, matching: assignment) { model.pages.select() }
            }
            Button("Separate Split Tabs", systemImage: "rectangle.split.2x1.slash") {
                guard !isSpaceLocked else { return }
                if model.browser.dissolveSplit(containing: tab.id, matching: assignment) { model.pages.select() }
            }
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - Actions

    private func move(by offset: Int) {
        guard !isSpaceLocked, model.browser.moveSplitMember(tab.id, by: offset, matching: assignment) else { return }
        OrbitHaptics.alignment()
    }
}

/// An open tab's move to a window of its own, as its context menu and the Window menu offer it.
@MainActor
struct OrbitTabWindowMove {
    // MARK: - Variables

    private let tab: TabStateModel
    private let space: SpaceModel
    /// The tab beside it, which the window it leaves goes on with.
    private let neighbor: TabStateModel?
    private let browser: BrowserStore
    private let pages: BrowserPagePool
    private let windows: BrowserMacWindows

    var isAvailable: Bool { neighbor != nil }

    // MARK: - Initializers

    init?(
        tab: TabStateModel, space: SpaceModel, openTabs: [TabStateModel], browser: BrowserStore,
        pages: BrowserPagePool, windows: BrowserMacWindows?
    ) {
        guard let windows, tab.placement == .current, !browser.isPrivateBrowsing else { return nil }
        self.tab = tab
        self.space = space
        neighbor = OrbitTabActions.neighbor(of: tab, in: openTabs)
        self.browser = browser
        self.pages = pages
        self.windows = windows
    }

    // MARK: - Actions - Moving

    func perform() {
        guard let neighbor else { return }
        if tab.id == browser.shownTab?.id {
            browser.selectTab(neighbor.id)
            pages.select()
        }
        windows.openNewWindow(
            moving: BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID),
            from: browser.windowID)
    }
}

@MainActor
enum OrbitTabActions {
    static func select(tab: TabStateModel, model: BrowserRootModel) {
        model.browser.selectTab(tab.id)
        model.pages.select()
    }

    static func accessibilityLabel(title: String, engineBadge: EngineKind?) -> String {
        engineBadge.map { String(localized: "\(title), \(String(localized: $0.title))") } ?? title
    }

    /// The whole title, which a narrow tab cuts short, with the engine where it isn't the usual one.
    static func tooltip(title: String, engineBadge: EngineKind?) -> String {
        engineBadge.map { String(localized: "\(title) (\(String(localized: $0.title)))") } ?? title
    }

    /// The Space's open tabs in the order the strip and the sidebar list them, folders taken apart. A Start Page
    /// has a place only while it shows, after the others.
    static func openTabs(in space: SpaceModel, browser: BrowserStore) -> [TabStateModel] {
        func tabs(in rows: [SidebarRow]) -> [TabStateModel] {
            rows.flatMap { row in
                row.kind.opensList
                    ? tabs(in: space.sidebar.inside(row.id).rows)
                    : (row.members.isEmpty ? [row.id] : row.members).compactMap(space.shownTab)
            }
        }
        let listed = tabs(in: space.sidebar.section(.current).rows)
        let ids = Set(listed.map(\.id))
        return listed + browser.shownCards.filter { $0.placement == .current && !ids.contains($0.id) }
    }

    /// Every open tab but `tab` and the ones split with it, which only go together.
    static func otherTabs(than tab: TabStateModel, in open: [TabStateModel]) -> [TabStateModel] {
        open.filter { !isTogether($0, tab) }
    }

    static func tabs(after tab: TabStateModel, in open: [TabStateModel]) -> [TabStateModel] {
        guard let last = open.lastIndex(where: { isTogether($0, tab) }) else { return [] }
        return Array(open[(last + 1)...])
    }

    /// The tab beside `tab`, the next one first.
    static func neighbor(of tab: TabStateModel, in open: [TabStateModel]) -> TabStateModel? {
        guard let index = open.firstIndex(where: { $0.id == tab.id }) else { return nil }
        return index + 1 < open.count ? open[index + 1] : index > 0 ? open[index - 1] : nil
    }

    private static let isTogether: (TabStateModel, TabStateModel) -> Bool = {
        $0.id == $1.id || ($1.splitGroupID != nil && $0.splitGroupID == $1.splitGroupID)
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
            } else if BrowserDurableTabCloseAction(browser: model.browser, spaceAccess: model.spaceAccess).perform(
                assignment)
            {
                model.pages.select()
            }
            return
        }
        let hadResidentPage = model.pages.residentPage(matching: assignment) != nil
        if model.browser.closeTab(tab.id, in: space.id) && !hadResidentPage {
            model.pages.reconcile()
            model.pages.select()
        }
    }
}
