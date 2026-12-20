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

    // MARK: - Actions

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
                let eventType = event.type
                let keyCode = eventType == .keyDown ? event.keyCode : 0
                let shouldEnd: Bool
                switch eventType {
                case .leftMouseUp, .leftMouseDown, .rightMouseDown:
                    shouldEnd = true
                case .keyDown:
                    shouldEnd = keyCode == 53
                case .mouseMoved:
                    shouldEnd = NSEvent.pressedMouseButtons & 1 == 0
                default:
                    shouldEnd = false
                }
                if shouldEnd {
                    MainActor.assumeIsolated {
                        self?.endDrag()
                    }
                }
                return event
            }
        }
        if globalMonitor == nil {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endDrag()
                }
            }
        }
        if resignObserver == nil {
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endDrag()
                }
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

// MARK: - Self-Contained Favicon Cache & Renderer

/// Lightweight NSCache decoding raw favicon bytes from `FaviconAssets` without
/// coupling Orbit to legacy Ohm tab icon machinery.
@MainActor
final class OrbitFaviconCache {
    static let shared = OrbitFaviconCache()
    private let cache = NSCache<NSData, NSImage>()

    private init() {
        cache.countLimit = 256
    }

    func image(for icon: FaviconAssets.Image) -> NSImage? {
        image(for: icon.data)
    }

    func image(for data: Data) -> NSImage? {
        let key = data as NSData
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let decoded = NSImage(data: data) else { return nil }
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
            } else if tab.nativeView == nil, let host = tab.address?.host(),
                let initial = host.split(separator: ".").first(where: { $0 != "www" })?.first
            {
                Text(verbatim: initial.uppercased())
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
            return "circle.inset.filled"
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
/// loads or an Ask tab is running. Reduce Motion shows a calm static arc.
struct OrbitQuietProgressRing: View {
    var size: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        .onAppear(perform: updateSpin)
        .onChange(of: reduceMotion) { _, _ in updateSpin() }
    }

    private func updateSpin() {
        if reduceMotion {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { isSpinning = false }
        } else {
            withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                isSpinning = true
            }
        }
    }
}

// MARK: - Topbar <-> Sidebar Tab Morph

extension View {
    /// Shares one tab's geometry between the Topbar and Sidebar rows so a layout
    /// switch morphs each tab in place. No-op without a namespace.
    @ViewBuilder
    func orbitTabMorph(id: UUID, in namespace: Namespace.ID?, isSource: Bool) -> some View {
        if let namespace {
            matchedGeometryEffect(id: id, in: namespace, isSource: isSource)
        } else {
            self
        }
    }
}

// MARK: - Tab Audio Speaker (Click to Mute)

/// Crisp speaker glyph shown while a tab plays or is muted; clicking toggles mute.
private struct OrbitTabAudioButton: View {
    let isMuted: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    static func label(isMuted: Bool) -> LocalizedStringKey {
        isMuted ? "Unmute Tab" : "Mute Tab"
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, cornerRadius: 4, showsHoverFill: true))
        .help(Self.label(isMuted: isMuted))
        .accessibilityLabel(Self.label(isMuted: isMuted))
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

    let tab: TabStateModel
    let space: SpaceModel
    let model: BrowserRootModel
    let layoutMode: LayoutMode
    let isActive: Bool
    var isPartOfActiveSplit: Bool = false
    /// Shared Topbar/Sidebar namespace for the tab morph.
    var tabsNamespace: Namespace.ID? = nil
    /// Exactly one mounted row per tab may be the morph source.
    var isMorphSource: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var dropEdge: OrbitTabDropEdge?
    @State private var rowSize: CGSize = .zero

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

    private var engineBadge: EngineKind? {
        model.browser.core.state.engineBadge(forTab: tab.id)
    }

    /// The tab's media session while it plays sound or is muted.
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

    var body: some View {
        Button(action: selectTab) {
            HStack(spacing: 7) {
                OrbitTabFaviconView(
                    tab: tab,
                    favicons: model.browser.core.state.favicons,
                    size: 18,
                    cornerRadius: 4,
                    isLoading: isBusy
                )
                Text(verbatim: displayTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(
                        isActive || isHovered
                            ? OrbitTokens.primaryInk(for: colorScheme)
                            : OrbitTokens.secondaryInk(for: colorScheme)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .orbitTrailingTitleFade(active: isHovered && audioSession == nil, fadeWidth: 14, clearWidth: 16)
            }
            .padding(.leading, 7)
            .padding(.trailing, audioSession != nil ? (isHovered ? 48 : 28) : 8)
            .frame(height: OrbitTokens.controlHeight)
            .frame(
                minWidth: layoutMode == .topbar ? OrbitTokens.topbarTabMinWidth : nil,
                maxWidth: layoutMode == .topbar ? OrbitTokens.topbarTabMaxWidth : .infinity,
                alignment: .leading
            )
            .contentShape(RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous))
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.985))
        .accessibilityLabel(OrbitTabActions.accessibilityLabel(title: displayTitle, engineBadge: engineBadge))
        .modifier(
            OrbitOptionalHelpModifier(text: OrbitTabActions.engineHelp(title: displayTitle, engineBadge: engineBadge))
        )
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityActions {
            if let audioSession {
                Button(OrbitTabAudioButton.label(isMuted: audioSession.isMuted)) { toggleMute(audioSession) }
            }
            Button("Close Tab", action: closeTab)
        }
        .overlay(alignment: .trailing) {
            if audioSession != nil || isHovered {
                HStack(spacing: 2) {
                    if let audioSession {
                        OrbitTabAudioButton(isMuted: audioSession.isMuted) { toggleMute(audioSession) }
                    }
                    if isHovered {
                        Button(action: closeTab) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, cornerRadius: 4, showsHoverFill: true))
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .scale(scale: CGFloat(DesignMotion.entranceScale)))
                        )
                        .help(String(localized: "Close Tab"))
                        .accessibilityLabel("Close Tab")
                    }
                }
                .padding(.trailing, 5)
            }
        }
        .background {
            if isActive || isPartOfActiveSplit {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(
                        isActive ? OrbitTokens.activeTabFill(for: colorScheme) : OrbitTokens.hoverFill(for: colorScheme)
                    )
                    .overlay {
                        if isActive {
                            RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                                .strokeBorder(OrbitTokens.activeTabRim(for: colorScheme), lineWidth: 0.5)
                        }
                    }
            } else if isHovered {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme))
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
        .orbitTabMorph(id: tab.id, in: tabsNamespace, isSource: isMorphSource)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                isHovered = hovering
            }
        }
        .draggable(
            OrbitTabDragTracker.shared.beginDrag(
                BrowserTabDragItem(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
            )
        )
        .onDrop(
            of: [.json],
            delegate: OrbitTabReorderDropDelegate(
                resolveEdge: { location in
                    layoutMode.dropEdge(for: location, in: rowSize)
                },
                canAccept: { item in
                    item.tabID != tab.id
                },
                activeEdge: $dropEdge,
                onDropItem: { item, edge in
                    guard item.tabID != tab.id else { return false }
                    let moved = withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) {
                        commitDrop(of: item, edge: edge)
                    }
                    if moved {
                        OrbitHaptics.alignment()
                    }
                    return moved
                }
            )
        )
        .contextMenu {
            OrbitTabContextMenuContent(tab: tab, space: space, model: model, onClose: closeTab)
                .labelStyle(.titleAndIcon)
        }
    }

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

    private func selectTab() {
        model.browser.selectTab(tab.id)
        model.pages.select()
    }

    private func toggleMute(_ session: BrowserMediaSessionSnapshot) {
        model.pages.setMuted(!session.isMuted, matching: assignment)
    }

    private func closeTab() {
        OrbitTabActions.close(tab: tab, in: space, model: model)
    }
}

// MARK: - Tab Reorder Insertion Line & Trailing Drop Zone

enum OrbitTabDropEdge: Equatable {
    case before
    case after

    var offset: CGFloat { self == .before ? -3 : 3 }
}

struct OrbitTabInsertionLine: View {
    enum Orientation {
        case horizontal
        case vertical

        var isHorizontal: Bool { self == .horizontal }
    }

    let orientation: Orientation

    @ViewBuilder
    private var line: some View {
        Circle()
            .frame(width: 5, height: 5)
        Capsule(style: .continuous)
            .frame(
                width: orientation.isHorizontal ? nil : 2,
                height: orientation.isHorizontal ? 2 : nil
            )
    }

    var body: some View {
        Group {
            if orientation.isHorizontal {
                HStack(spacing: -1) { line }
                    .frame(maxWidth: .infinity)
                    .frame(height: 2)
            } else {
                VStack(spacing: -1) { line }
                    .frame(width: 2)
                    .frame(maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color.accentColor)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Invisible trailing append drop target after the last tab in a Sidebar section
/// or Topbar strip. Shows the 2 pt accent insertion line only while a tab drag
/// hovers over it, and fires a subtle alignment haptic on a successful move.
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
                        .offset(
                            x: axis == .horizontal ? -3 : 0,
                            y: axis == .vertical ? -3 : 0
                        )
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
                        if moved {
                            OrbitHaptics.alignment()
                        }
                        return moved
                    }
                )
            )
            .accessibilityHidden(true)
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
        if activeEdge != nextEdge {
            activeEdge = nextEdge
        }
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

/// Renders 2 or more tabs belonging to the same split group inside a single `30 pt`
/// row or horizontal Topbar pill (`[fav] A  |  [fav] B`) separated by an ultra-fine
/// `0.5 pt` hairline.
struct OrbitInlineSplitTabRowView: View {
    let members: [TabStateModel]
    let space: SpaceModel
    let model: BrowserRootModel
    var layoutMode: OrbitTabRowView.LayoutMode = .sidebar
    var tabsNamespace: Namespace.ID? = nil
    let selectedTabID: UUID?
    /// Exactly one mounted row per tab may be the morph source.
    var isMorphSource: Bool = true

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
                    layoutMode: layoutMode,
                    isActive: member.id == selectedTabID
                )
                .orbitTabMorph(id: member.id, in: tabsNamespace, isSource: isMorphSource)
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
            } else if layoutMode == .topbar {
                RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                    .fill(OrbitTokens.hoverFill(for: colorScheme).opacity(0.45))
                    .overlay {
                        RoundedRectangle(cornerRadius: OrbitTokens.tabCornerRadius, style: .continuous)
                            .strokeBorder(OrbitTokens.hairlineDivider(for: colorScheme), lineWidth: 0.5)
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
    let layoutMode: OrbitTabRowView.LayoutMode
    let isActive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var assignment: BrowserTabRuntimeAssignment {
        BrowserTabRuntimeAssignment(tabID: tab.id, spaceID: space.id, profileID: space.profileID)
    }

    private var isLoading: Bool {
        model.pages.residentPage(matching: assignment)?.live.isLoading == true
    }

    private var displayTitle: String {
        let resolved = tab.shownTitle(in: model.browser.core.state)
        return resolved.isEmpty ? String(localized: "Untitled") : resolved
    }

    private var engineBadge: EngineKind? {
        model.browser.core.state.engineBadge(forTab: tab.id)
    }

    var body: some View {
        Button {
            model.browser.selectTab(tab.id)
            model.pages.select()
        } label: {
            HStack(spacing: 5) {
                OrbitTabFaviconView(
                    tab: tab,
                    favicons: model.browser.core.state.favicons,
                    size: 16,
                    cornerRadius: 4,
                    isLoading: isLoading
                )
                Text(verbatim: displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(
                        isActive || isHovered
                            ? OrbitTokens.primaryInk(for: colorScheme)
                            : OrbitTokens.secondaryInk(for: colorScheme)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .orbitTrailingTitleFade(active: isHovered, fadeWidth: 12, clearWidth: 14)
            }
            .padding(.horizontal, 6)
            .frame(
                minWidth: layoutMode == .topbar ? 76 : nil,
                maxWidth: layoutMode == .topbar ? 132 : .infinity,
                maxHeight: .infinity,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.985))
        .accessibilityLabel(OrbitTabActions.accessibilityLabel(title: displayTitle, engineBadge: engineBadge))
        .modifier(
            OrbitOptionalHelpModifier(text: OrbitTabActions.engineHelp(title: displayTitle, engineBadge: engineBadge))
        )
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityActions {
            Button("Close Tab") {
                OrbitTabActions.close(tab: tab, in: space, model: model)
            }
        }
        .overlay(alignment: .trailing) {
            if isHovered {
                Button {
                    OrbitTabActions.close(tab: tab, in: space, model: model)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(OrbitTokens.secondaryInk(for: colorScheme))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(OrbitPressButtonStyle(pressedScale: 0.92, cornerRadius: 4, showsHoverFill: true))
                .padding(.trailing, 4)
                .help(String(localized: "Close Tab"))
                .accessibilityLabel("Close Tab")
            }
        }
        .background {
            if isHovered {
                OrbitTokens.hoverFill(for: colorScheme)
            } else if isActive {
                OrbitTokens.activeTabFill(for: colorScheme).opacity(0.55)
            }
        }
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : OrbitTokens.microSpring) { isHovered = hovering }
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
            .labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - Title Fade Mask

extension View {
    fileprivate func orbitTrailingTitleFade(active: Bool, fadeWidth: CGFloat, clearWidth: CGFloat) -> some View {
        mask {
            if active {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: fadeWidth)
                    Color.clear.frame(width: clearWidth)
                }
            } else {
                Color.black
            }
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
            if model.browser.canMoveSplitMember(tab.id, by: -1, matching: spaceAssignment) {
                Button {
                    _ = model.browser.moveSplitMember(tab.id, by: -1, matching: spaceAssignment)
                } label: {
                    Label("Move Left", systemImage: "arrow.left")
                }
            }
            if model.browser.canMoveSplitMember(tab.id, by: 1, matching: spaceAssignment) {
                Button {
                    _ = model.browser.moveSplitMember(tab.id, by: 1, matching: spaceAssignment)
                } label: {
                    Label("Move Right", systemImage: "arrow.right")
                }
            }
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

        if !otherEngines.isEmpty, let page = residentPage, let currentEngine = page.corePage.currentEngine {
            Divider()
            Menu {
                Group {
                    Label(
                        "Using \(String(localized: currentEngine.title))",
                        systemImage: "checkmark"
                    )
                    .disabled(true)
                    Divider()
                    ForEach(otherEngines, id: \.self) { engine in
                        let engineName = String(localized: engine.title)
                        Button {
                            page.corePage.move(to: engine)
                        } label: {
                            Label("Open Page in \(engineName)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        if let origin = page.corePage.currentSiteOrigin {
                            Button {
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

        Divider()

        Button(role: .destructive, action: onClose) {
            Label("Close Tab", systemImage: "xmark")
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
            } else if model.browser.performPageDismissal(
                of: [assignment],
                operation: {
                    model.browser.closeDurableTab(assignment)
                })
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

private struct OrbitOptionalHelpModifier: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if let text {
            content.help(text)
        } else {
            content
        }
    }
}
