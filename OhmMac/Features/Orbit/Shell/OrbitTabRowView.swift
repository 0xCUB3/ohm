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

private struct OrbitTabCellView: View {
    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    var centered = false
    let isActive: Bool
    let isHovered: Bool
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = .infinity
    var maxHeight: CGFloat? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var isLoading: Bool {
        model.pages.residentPage(matching: assignment)?.live.isLoading == true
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
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            HStack(spacing: centered ? 6 : OrbitSidebarMetrics.iconSpacing) {
                if tab.nativeView == .ask {
                    Image(systemName: "sparkles").frame(width: centered ? 16 : OrbitSidebarMetrics.iconSize)
                } else {
                    OrbitTabFaviconView(
                        tab: tab,
                        favicons: model.browser.core.state.favicons,
                        size: centered ? 16 : OrbitSidebarMetrics.iconSize,
                        cornerRadius: 4,
                        isLoading: isLoading
                    )
                }
                Text(verbatim: displayTitle)
                    .font(centered ? .system(size: 13) : OrbitSidebarMetrics.titleFont)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.leading, centered ? 20 : OrbitSidebarMetrics.rowInset)
            .padding(.trailing, audioSession != nil ? 42 : (isHovered || centered ? 22 : OrbitSidebarMetrics.rowInset))
            .frame(
                height: maxHeight == nil ? (centered ? OrbitTokens.controlHeight : OrbitSidebarMetrics.rowHeight) : nil
            )
            .frame(
                minWidth: minWidth, maxWidth: maxWidth, maxHeight: maxHeight, alignment: centered ? .center : .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(OrbitTabActions.accessibilityLabel(title: displayTitle, engineBadge: engineBadge))
        .orbitOptionalHelp(OrbitTabActions.engineHelp(title: displayTitle, engineBadge: engineBadge))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityActions {
            if let audioSession {
                Button(OrbitTabAudioButton.label(isMuted: audioSession.isMuted)) {
                    model.pages.setMuted(!audioSession.isMuted, matching: assignment)
                }
            }
            Button("Close Tab") {
                OrbitTabActions.close(tab: tab, in: space, model: model)
            }
        }
        .overlay(alignment: .trailing) {
            if let audioSession {
                OrbitTabAudioButton(isMuted: audioSession.isMuted) {
                    model.pages.setMuted(!audioSession.isMuted, matching: assignment)
                }
                .padding(.trailing, !centered && isHovered ? 25 : 5)
            }
        }
        .overlay(alignment: centered ? .leading : .trailing) {
            if isHovered {
                BrowserTabCloseButton(tab: tab, space: space, model: model)
            }
        }
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            )
        )
        .contextMenu {
            OrbitTabContextMenuContent(
                tab: tab,
                space: space,
                model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) }
            )
            if centered {
                Divider()
                BrowserCustomizeToolbarButton()
            }
        }
    }
}

struct BrowserTabCloseButton: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel

    var body: some View {
        Button {
            OrbitTabActions.close(tab: tab, in: space, model: model)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("Close Tab")
        .accessibilityLabel("Close Tab")
        .padding(.horizontal, 5)
    }
}

// MARK: - Unified Orbit Tab Row (Topbar & Sidebar)

/// Unified `30 pt` tab pill shared by Topbar and Sidebar.
///
/// Transparent when idle, soft translucent pill when active or hovered,
/// with close button revealed on hover.
struct OrbitTabRowView: View {
    // MARK: - Types

    struct LayoutMode: Equatable {
        static let topbar = LayoutMode(
            insertionOrientation: .vertical,
            beforeAlignment: .leading,
            afterAlignment: .trailing,
            usesHorizontalAxis: true
        )
        static let sidebar = LayoutMode(
            insertionOrientation: .horizontal,
            beforeAlignment: .top,
            afterAlignment: .bottom,
            usesHorizontalAxis: false
        )

        let insertionOrientation: OrbitTabInsertionLine.Orientation
        let beforeAlignment: Alignment
        let afterAlignment: Alignment
        let usesHorizontalAxis: Bool

        func alignment(for edge: OrbitTabDropEdge?) -> Alignment {
            edge == .after ? afterAlignment : beforeAlignment
        }

        func dropEdge(for location: CGPoint, in size: CGSize) -> OrbitTabDropEdge {
            let extent = usesHorizontalAxis ? size.width : size.height
            guard extent > 0 else { return .before }
            let coordinate = usesHorizontalAxis ? location.x : location.y
            return coordinate < extent / 2 ? .before : .after
        }

        func insertionOffset(for edge: OrbitTabDropEdge) -> CGSize {
            usesHorizontalAxis ? CGSize(width: edge.offset, height: 0) : CGSize(width: 0, height: edge.offset)
        }
    }

    // MARK: - Variables

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: LayoutMode
    let isActive: Bool
    var isPartOfActiveSplit: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var dropEdge: OrbitTabDropEdge?
    @State private var rowSize: CGSize = .zero

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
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
            maxWidth: .infinity
        )
        .background {
            if isActive || isPartOfActiveSplit {
                if layoutMode == .topbar {
                    Capsule().fill(.background)
                } else {
                    OrbitSidebarActiveTabBackground()
                }
            } else if layoutMode == .sidebar && isHovered {
                OrbitSidebarMetrics.rowShape.fill(.primary.opacity(0.07))
            }
        }
        .overlay(alignment: layoutMode.alignment(for: dropEdge)) {
            if let dropEdge {
                OrbitTabInsertionLine(orientation: layoutMode.insertionOrientation)
                    .offset(layoutMode.insertionOffset(for: dropEdge))
            }
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            rowSize = $0
        }
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
        }
        .onDrop(
            of: [.json],
            delegate: OrbitTabReorderDropDelegate(
                resolveEdge: { layoutMode.dropEdge(for: $0, in: rowSize) },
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

private struct OrbitSidebarActiveTabBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let fill = isDark ? Color.white.opacity(0.14) : Color.white.opacity(0.72)
        let rim = isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
        let shadow = Color.black.opacity(isDark ? 0.24 : 0.07)
        OrbitSidebarMetrics.rowShape
            .fill(fill)
            .shadow(color: shadow, radius: 3, x: 0, y: 1)
            .overlay {
                OrbitSidebarMetrics.rowShape
                    .strokeBorder(rim, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Tab Reorder Insertion Line & Trailing Drop Zone

enum OrbitTabDropEdge: Equatable {
    case before
    case after

    var offset: CGFloat { self == .before ? -2 : 2 }
}

struct OrbitTabInsertionLine: View {
    enum Orientation {
        case horizontal
        case vertical

        var isHorizontal: Bool { self == .horizontal }
    }

    let orientation: Orientation

    var body: some View {
        Capsule(style: .continuous)
            .fill(Color.accentColor)
            .frame(
                width: orientation.isHorizontal ? nil : 2,
                height: orientation.isHorizontal ? 2 : nil
            )
            .frame(
                maxWidth: orientation.isHorizontal ? .infinity : nil,
                maxHeight: orientation.isHorizontal ? nil : .infinity
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Invisible trailing append drop target after the last tab in a Sidebar section
/// or Topbar strip.
struct OrbitTabTrailingDropZone: View {
    enum Axis {
        case vertical
        case horizontal
    }

    let axis: Axis
    let placement: TabPlacement
    let folderID: UUID?
    let space: SpaceModel
    let model: BrowserRootModel
    var length: CGFloat = 10

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropEdge: OrbitTabDropEdge?

    private var spaceAssignment: BrowserSpaceRuntimeAssignment {
        BrowserSpaceRuntimeAssignment(space: space)
    }

    var body: some View {
        Color.clear
            .frame(
                maxWidth: axis == .vertical ? .infinity : nil,
                minHeight: axis == .vertical ? length : nil
            )
            .frame(
                width: axis == .horizontal ? length : nil,
                height: axis == .horizontal ? OrbitTokens.controlHeight : nil
            )
            .contentShape(Rectangle())
            .overlay(alignment: axis == .vertical ? .top : .leading) {
                if dropEdge != nil {
                    OrbitTabInsertionLine(orientation: axis == .vertical ? .horizontal : .vertical)
                        .offset(x: axis == .horizontal ? -2 : 0, y: axis == .vertical ? -2 : 0)
                }
            }
            .onDrop(
                of: [.json],
                delegate: OrbitTabReorderDropDelegate(
                    resolveEdge: { _ in .after },
                    canAccept: { _ in true },
                    activeEdge: $dropEdge,
                    onDropItem: { item, _ in
                        let moved = withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                            model.browser.moveTab(
                                item,
                                to: placement,
                                folderID: folderID,
                                before: nil,
                                matching: spaceAssignment
                            )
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
                .background(.primary.opacity(selected ? 0.13 : hovered ? 0.07 : 0), in: Capsule())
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
            OrbitTabContextMenuContent(
                tab: tab, space: space, model: model,
                onClose: { OrbitTabActions.close(tab: tab, in: space, model: model) })
        }
        .overlay(alignment: dropEdge == .after ? .trailing : .leading) {
            if dropEdge != nil { OrbitTabInsertionLine(orientation: .vertical) }
        }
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
    var layoutMode: OrbitTabRowView.LayoutMode = .sidebar
    let selectedTabID: UUID?

    private var containsSelected: Bool {
        guard let selectedTabID else { return false }
        return members.contains { $0.id == selectedTabID }
    }

    var body: some View {
        let shape =
            layoutMode == .sidebar
            ? OrbitSidebarMetrics.rowShape
            : RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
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
                if layoutMode == .sidebar {
                    OrbitSidebarActiveTabBackground()
                } else {
                    shape
                        .fill(Color.primary.opacity(0.08))
                        .overlay {
                            shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.65), lineWidth: 0.5)
                        }
                }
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                Rectangle().fill(Color.primary.opacity(0.06))
            }
        }
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
        }
    }
}

// MARK: - Native Tab Context Menu & Shared Actions

struct OrbitTabContextMenuContent: View {
    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let onClose: () -> Void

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

    private var otherEngines: [EngineKind] {
        residentPage?.corePage.otherEngines ?? []
    }

    var body: some View {
        if !isSpaceLocked {
            Group {
                Button {
                    guard !isSpaceLocked else { return }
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

                if let audioSession {
                    Button {
                        guard !isSpaceLocked else { return }
                        model.pages.setMuted(!audioSession.isMuted, matching: tabAssignment)
                    } label: {
                        Label(
                            OrbitTabAudioButton.label(isMuted: audioSession.isMuted),
                            systemImage: audioSession.isMuted ? "speaker.wave.2" : "speaker.slash"
                        )
                    }
                }

                if let link = copiedLink {
                    Button {
                        guard !isSpaceLocked, BrowserPageLinkClipboard.copy(link) else { return }
                        model.chrome.showURLCopiedFeedback()
                    } label: {
                        Label("Copy Link", systemImage: "link")
                    }
                }

                Divider()

                splitMenuSection

                Button {
                    guard !isSpaceLocked else { return }
                    if model.browser.duplicateTab(tab.id, matching: spaceAssignment) != nil {
                        model.pages.reconcile()
                        model.pages.select()
                    }
                } label: {
                    Label("Duplicate", systemImage: "plus.square.on.square")
                }

                if tab.placement != .pinned, !tab.isStartPage {
                    let isSaved = tab.placement == .saved
                    Button {
                        guard !isSpaceLocked else { return }
                        if model.browser.moveTab(tab.id, matching: spaceAssignment, to: isSaved ? .current : .saved) {
                            model.pages.select()
                        }
                    } label: {
                        Label(
                            isSaved ? "Move to Current Tabs" : "Save Tab",
                            systemImage: isSaved ? "rectangle.stack" : "bookmark"
                        )
                    }
                }

                Button {
                    guard !isSpaceLocked else { return }
                    do {
                        _ = try model.browser.togglePin(tab.id)
                        model.pages.select()
                    } catch {
                        BrowserNoticeCenter.shared.post(.failure(error.localizedDescription))
                    }
                } label: {
                    Label(
                        tab.placement == .pinned ? "Unpin Tab" : "Pin Tab",
                        systemImage: tab.placement == .pinned ? "pin.slash" : "pin"
                    )
                }

                moveToSpaceMenu

                if let adBlockAction {
                    Divider()
                    Button {
                        guard !isSpaceLocked else { return }
                        adBlockAction.perform(core: model.browser.core, pages: model.pages, targetPage: residentPage)
                    } label: {
                        Label(adBlockAction.title, systemImage: adBlockAction.systemImage)
                    }
                }

                engineMenu

                Divider()

                if canUnloadTab {
                    Button {
                        guard !isSpaceLocked, canUnloadTab else { return }
                        _ = model.pages.unloadPage(for: tab.id, matching: spaceAssignment)
                    } label: {
                        Label("Unload Tab", systemImage: "minus")
                    }
                }

                Button(role: .destructive) {
                    guard !isSpaceLocked else { return }
                    onClose()
                } label: {
                    Label("Close Tab", systemImage: "xmark")
                }
            }
            .labelStyle(.titleAndIcon)
        }
    }

    @ViewBuilder
    private var splitMenuSection: some View {
        if model.browser.canSplitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
            Button {
                guard !isSpaceLocked else { return }
                if model.browser.splitTabWithSelectedTab(tab.id, matching: spaceAssignment) {
                    model.pages.select()
                }
            } label: {
                Label("Open in Split", systemImage: "rectangle.split.2x1")
            }
        } else if tab.splitGroupID != nil {
            if model.browser.canMoveSplitMember(tab.id, by: -1, matching: spaceAssignment) {
                Button {
                    guard !isSpaceLocked else { return }
                    _ = model.browser.moveSplitMember(tab.id, by: -1, matching: spaceAssignment)
                } label: {
                    Label("Move Left", systemImage: "arrow.left")
                }
            }
            if model.browser.canMoveSplitMember(tab.id, by: 1, matching: spaceAssignment) {
                Button {
                    guard !isSpaceLocked else { return }
                    _ = model.browser.moveSplitMember(tab.id, by: 1, matching: spaceAssignment)
                } label: {
                    Label("Move Right", systemImage: "arrow.right")
                }
            }
            Button {
                guard !isSpaceLocked else { return }
                if model.browser.removeTabFromSplit(tab.id, matching: spaceAssignment) {
                    model.pages.select()
                }
            } label: {
                Label("Remove from Split", systemImage: "rectangle.split.2x1.slash")
            }
        }
    }

    @ViewBuilder
    private var moveToSpaceMenu: some View {
        let destinations = moveDestinationSpaces
        if !destinations.isEmpty {
            Menu {
                Group {
                    ForEach(destinations) { otherSpace in
                        Button {
                            guard !isSpaceLocked, !model.spaceAccess.isLocked(otherSpace) else { return }
                            let destination = BrowserSpaceRuntimeAssignment(space: otherSpace)
                            if model.browser.moveTab(tab.id, matching: spaceAssignment, into: destination) {
                                model.pages.reconcile()
                                model.pages.select()
                            }
                        } label: {
                            let symbol =
                                otherSpace.settings.symbol.isEmpty
                                ? "circle.grid.2x2"
                                : otherSpace.settings.symbol
                            Label(otherSpace.settings.name, systemImage: symbol)
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                Label("Move to Space", systemImage: "arrow.right.square")
            }
        }
    }

    @ViewBuilder
    private var engineMenu: some View {
        if !otherEngines.isEmpty, let page = residentPage, let currentEngine = page.corePage.currentEngine {
            Divider()
            Menu {
                Group {
                    Label("Using \(String(localized: currentEngine.title))", systemImage: "checkmark")
                        .disabled(true)
                    Divider()
                    ForEach(otherEngines, id: \.self) { engine in
                        let engineName = String(localized: engine.title)
                        Button {
                            guard !isSpaceLocked else { return }
                            page.corePage.move(to: engine)
                        } label: {
                            Label("Open Page in \(engineName)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        if let origin = page.corePage.currentSiteOrigin {
                            Button {
                                guard !isSpaceLocked else { return }
                                page.corePage.openCurrentSite(on: engine)
                            } label: {
                                Label(
                                    page.corePage.isInPrivateWorkspace
                                        ? "Use \(engineName) for \(origin.shortDisplayName) This Session"
                                        : "Always Open \(origin.shortDisplayName) in \(engineName)",
                                    systemImage: "globe"
                                )
                            }
                        }
                    }
                    if let rule = page.corePage.savedSiteEngineRule {
                        Divider()
                        Button {
                            guard !isSpaceLocked else { return }
                            page.corePage.forgetSavedSiteEngineRule()
                        } label: {
                            Label(
                                "Use Default Engine for \(rule.origin.shortDisplayName)",
                                systemImage: "arrow.uturn.backward"
                            )
                        }
                    }
                }
                .labelStyle(.titleAndIcon)
            } label: {
                Label("Engine", systemImage: "arrow.triangle.2.circlepath")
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
            _ = model.browser.closeTab(tab.id, in: space.id)
            model.pages.reconcile()
            model.pages.select()
        }
    }
}
