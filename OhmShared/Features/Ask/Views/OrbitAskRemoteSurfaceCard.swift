import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Inline Remote Surface Deck

/// Shows the live remote browser tabs, app windows and simulators driven by a paired Mac for one Ask chat.
/// Actively working surfaces come first; when multiple surfaces exist, a compact pill switcher lets the user flip.
struct OrbitAskRemoteSurfaceDeck: View {
    // MARK: - Variables

    let surfaces: [AskRemoteSurface]
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let hostName: String
    let hostSymbol: String
    /// Opens a page's address on this device. Without one, the chat's own way of opening links does.
    var openHere: ((URL) -> Bool)? = nil
    var isWatched: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.ohmAccent) private var ohmAccent
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var selectedID: UUID?
    @State private var isExpanded = false
    @State private var lastWorkingIDs: Set<UUID> = []

    /// What there is still a reason to show. A page is done with once the chat is, unless the person took it over and
    /// needs the way back. Apps and simulators stay, as only the Mac has them.
    private var orderedSurfaces: [AskRemoteSurface] {
        let shown = surfaces.filter {
            $0.kind != .tab || thread.isRunning || $0.isWorking || thread.leaseHeldByUser
        }
        return shown.filter(\.isWorking) + shown.filter { !$0.isWorking }
    }

    private var selectedSurface: AskRemoteSurface? {
        guard let selectedID else { return orderedSurfaces.first }
        return orderedSurfaces.first { $0.id == selectedID } ?? orderedSurfaces.first
    }

    private var workingIDs: Set<UUID> {
        Set(surfaces.lazy.filter(\.isWorking).map(\.id))
    }

    private var surfaceIDs: [UUID] {
        orderedSurfaces.map(\.id)
    }

    /// Only expand the live preview card automatically when the person took over or an app/simulator needs attention.
    /// Background browser tabs stay tucked into compact chips until tapped.
    private var showsPreviewCard: Bool {
        guard let active = selectedSurface else { return false }
        return isExpanded || thread.leaseHeldByUser || active.kind != .tab
    }

    private var prefersCornerCard: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular
        #else
            true
        #endif
    }

    /// The deck makes way for a waiting approval that shows or opens the page itself, and stays hidden
    /// when Remote Live Page is disabled on the host Mac.
    private var shouldShowDeck: Bool {
        let allows = ask.takeover.allowsRemoteTakeover(on: thread.hostDeviceID)
        return allows && thread.pendingApproval?.opensRemotePage(in: thread, allowsTakeover: allows) != true
            && selectedSurface != nil
    }

    // MARK: - Body

    var body: some View {
        Group {
            if shouldShowDeck, let active = selectedSurface {
                VStack(alignment: prefersCornerCard ? .trailing : .leading, spacing: 8) {
                    surfaceSwitcher(selected: active)
                    if showsPreviewCard {
                        OrbitAskRemoteSurfaceInlineCard(
                            surface: active,
                            thread: thread,
                            ask: ask,
                            hostName: hostName,
                            hostSymbol: hostSymbol,
                            openHere: openHere,
                            isWatched: isWatched
                        )
                        .frame(maxWidth: prefersCornerCard ? 360 : .infinity, alignment: .leading)
                        .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
                    }
                }
                .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
                .onAppear {
                    lastWorkingIDs = workingIDs
                    if selectedID == nil || !orderedSurfaces.contains(where: { $0.id == selectedID }) {
                        selectedID = orderedSurfaces.first?.id
                    }
                }
                .onChange(of: surfaceIDs) { _, ids in
                    if let current = selectedID, !ids.contains(current) {
                        selectedID = ids.first
                    } else if selectedID == nil {
                        selectedID = ids.first
                    }
                }
                .onChange(of: workingIDs) { _, current in
                    let newlyWorking = current.subtracting(lastWorkingIDs)
                    lastWorkingIDs = current
                    if let next = orderedSurfaces.first(where: { newlyWorking.contains($0.id) }) {
                        withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
                            selectedID = next.id
                        }
                    }
                }
                .accessibilityIdentifier("orbit-ask-remote-surface-deck")
            }
        }
        .animation(
            OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion),
            value: shouldShowDeck ? selectedSurface?.id : nil
        )
        .animation(
            OhmMotion.resolved(OhmMotion.morph, reduceMotion: reduceMotion),
            value: surfaceIDs
        )
        .animation(
            OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion),
            value: showsPreviewCard
        )
    }

    // MARK: - Actions - Subviews

    private func surfaceSwitcher(selected: AskRemoteSurface) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(orderedSurfaces) { surface in
                    let isSelected = surface.id == selected.id && showsPreviewCard
                    Button {
                        withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
                            if selectedID == surface.id, showsPreviewCard, !thread.leaseHeldByUser,
                                surface.kind == .tab
                            {
                                isExpanded = false
                            } else {
                                selectedID = surface.id
                                isExpanded = true
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if surface.isWorking {
                                OrbitQuietProgressRing(size: 10)
                            } else {
                                Image(systemName: surface.symbol)
                                    .font(.system(size: 10, weight: .medium))
                            }
                            Text(verbatim: surface.title)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 180)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(isSelected ? ohmAccent : .secondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - Inline Remote Surface Card

/// Native inline card previewing one remote browser tab, app window or simulator inside an Ask conversation.
struct OrbitAskRemoteSurfaceInlineCard: View {
    // MARK: - Static Variables

    private static let cardShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    private static let previewShape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    /// A phone as wide as the card would push the chat off the screen.
    private static let tallestPreview: CGFloat = 320
    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "0.0.0.0", "::1"]

    // MARK: - Variables

    let surface: AskRemoteSurface
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let hostName: String
    let hostSymbol: String
    var openHere: ((URL) -> Bool)? = nil
    var isWatched: Bool = true

    @Environment(\.ohmAccent) private var ohmAccent
    @Environment(\.self) private var environment
    @State private var isPreviewHovered = false

    private var openTitle: LocalizedStringKey {
        switch surface.kind {
        case .tab: "View on Mac"
        case .app: "Open Window"
        case .device: "Open \(surface.title)"
        }
    }

    private var closeTitle: LocalizedStringKey {
        surface.kind == .tab ? "Close Tab" : "Stop Using \(surface.title)"
    }

    private var openSymbol: String { surface.kind == .device ? surface.symbol : "macwindow" }

    /// The page's address where it can be opened on this device. A local server is only there on the Mac.
    private var addressHere: URL? {
        guard surface.kind == .tab, let url = surface.urlString.flatMap(URL.init(string:)),
            ExternalWebLink.accepts(url),
            let host = url.host()?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[].")),
            !Self.localHosts.contains(host), !host.hasSuffix(".localhost")
        else { return nil }
        return url
    }

    private var isLiveExpanded: Bool {
        thread.isRunning || surface.isWorking
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isLiveExpanded || surface.kind == .tab {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow
                    if isLiveExpanded { previewViewport }
                    if surface.kind == .tab { pageButtons }
                }
            } else {
                HStack(spacing: 10) {
                    headerRow
                    Button(openTitle, action: openSurface)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                }
            }
        }
        .padding(12)
        .background(.fill.quaternary, in: Self.cardShape)
        .contextMenu {
            Group {
                if let addressHere {
                    Button("Open Here", systemImage: "arrow.up.right.square") { open(addressHere) }
                }
                Button(openTitle, systemImage: openSymbol) { openSurface() }
                if surface.canClose {
                    Divider()
                    Button(closeTitle, systemImage: "xmark") { closeSurface() }
                }
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("orbit-ask-remote-surface-inline-card")
    }

    // MARK: - Actions - Subviews

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: surface.symbol)
                .font(.orbitAsk(14, weight: .medium, iOS: .subheadline))
                .foregroundStyle(.secondary)
                .frame(width: OrbitAskStepMetrics.iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: surface.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Image(systemName: hostSymbol)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .overlay(alignment: .bottomTrailing) {
                            Circle()
                                .fill(surface.isWorking ? OhmStatusTone.success.color : Color.secondary.opacity(0.5))
                                .frame(width: 7, height: 7)
                                .overlay {
                                    Circle()
                                        .strokeBorder(.background, lineWidth: 1.5)
                                }
                                .offset(x: 3, y: 2)
                        }
                    Text(verbatim: hostName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !thread.isRunning, surface.canClose {
                Button {
                    closeSurface()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .accessibilityLabel(closeTitle)
                .help(closeTitle)
            }
        }
    }

    /// Opening the page on this device, and seeing it where it is: side by side where both fit, as large text may not.
    private var pageButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { pageActions }
            VStack(alignment: .leading, spacing: 8) { pageActions }
        }
        .labelStyle(.titleAndIcon)
        .controlSize(.small)
    }

    @ViewBuilder
    private var pageActions: some View {
        if let addressHere {
            Button("Open Here", systemImage: "arrow.up.right.square") { open(addressHere) }
                .buttonStyle(.borderedProminent)
                .tint(ohmAccent)
                .foregroundStyle(ohmAccent.resolve(in: environment).glyph)
                .accessibilityIdentifier("orbit-ask-remote-surface-open-here")
        }
        Button(openTitle, systemImage: openSymbol, action: openSurface)
            .buttonStyle(.bordered)
    }

    private var previewViewport: some View {
        Button {
            openSurface()
        } label: {
            OrbitAskRemotePreviewImage(
                surface: surface, symbolSize: 28, placeholderRingSize: 18, takeover: ask.takeover,
                threadID: thread.id, hostDeviceID: thread.hostDeviceID, remoteSessionID: thread.remoteSessionID,
                isWatched: isWatched
            )
            .frame(maxWidth: .infinity)
            .aspectRatio(surface.aspect ?? 16 / 10, contentMode: .fit)
            .frame(maxWidth: surface.aspect.map { $0 * Self.tallestPreview } ?? .infinity)
            .background(.background)
            .clipShape(Self.previewShape)
            .overlay {
                Self.previewShape.strokeBorder(.primary.opacity(isPreviewHovered ? 0.18 : 0.10), lineWidth: 0.5)
            }
            .contentShape(Self.previewShape)
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
        .frame(maxWidth: .infinity)
        #if os(macOS)
            .onHover { inside in
                withAnimation(OhmMotion.hoverFade) { isPreviewHovered = inside }
            }
        #endif
        .accessibilityLabel(openTitle)
        .accessibilityIdentifier("orbit-ask-remote-surface-open")
        .help(openTitle)
    }

    // MARK: - Actions - Commands

    private func open(_ url: URL) {
        if let openHere { _ = openHere(url) } else { _ = ask.openLink?(url, nil) }
    }

    private func openSurface() {
        ask.openRemoteTakeover(for: surface, in: thread)
    }

    private func closeSurface() {
        guard let hostID = thread.hostDeviceID, let sessionID = thread.remoteSessionID else { return }
        Task {
            await ask.takeover.closeSurface(surface.id, in: thread.id, remoteSessionID: sessionID, hostDeviceID: hostID)
        }
    }
}

// MARK: - Shared Remote Preview Image

/// Shows a remote surface's exact-pixel redacted thumbnail from the controller's event stream,
/// keeping the previous frame while resizing and falling back to legacy inline JPEG bytes for older hosts.
struct OrbitAskRemotePreviewImage: View {
    // MARK: - Types

    private struct WatchKey: Equatable {
        let surfaceID: UUID
        let threadID: UUID?
        let hostDeviceID: UUID?
        let remoteSessionID: UUID?
        let pixelWidth: Int
        let pixelHeight: Int
        let isWatched: Bool
    }

    // MARK: - Variables

    let surface: AskRemoteSurface
    var symbolSize: CGFloat = 24
    var placeholderRingSize: CGFloat = 18
    var takeover: AskTakeoverController? = nil
    var threadID: UUID? = nil
    var hostDeviceID: UUID? = nil
    var remoteSessionID: UUID? = nil
    var isWatched: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var viewSize: CGSize = .zero
    @State private var legacyImage: CGImage?
    @State private var legacySurfaceID: UUID?

    private var watchKey: WatchKey {
        let scale = max(1, displayScale)
        let pixelW = viewSize.width >= 1 ? max(64, Int((viewSize.width * scale).rounded())) : 0
        let pixelH = viewSize.height >= 1 ? max(64, Int((viewSize.height * scale).rounded())) : 0
        return WatchKey(
            surfaceID: surface.id, threadID: threadID, hostDeviceID: hostDeviceID,
            remoteSessionID: remoteSessionID, pixelWidth: pixelW, pixelHeight: pixelH, isWatched: isWatched)
    }

    private var streamedImage: CGImage? {
        guard let takeover, let threadID else { return nil }
        return takeover.previewSnapshot(for: surface.id, in: threadID)?.image
    }

    // MARK: - Body

    var body: some View {
        let shown = streamedImage ?? (legacySurfaceID == surface.id ? legacyImage : nil)
        Color.clear
            .overlay(alignment: shown == nil ? .center : .top) {
                if let shown {
                    Image(decorative: shown, scale: max(1, displayScale))
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if surface.isWorking {
                    OrbitQuietProgressRing(size: placeholderRingSize)
                } else {
                    Image(systemName: surface.symbol)
                        .font(.system(size: symbolSize))
                        .foregroundStyle(.secondary)
                        .opacity(0.55)
                }
            }
            .clipped()
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                if abs(newSize.width - viewSize.width) >= 1 || abs(newSize.height - viewSize.height) >= 1 {
                    viewSize = newSize
                }
            }
            .task(id: watchKey) {
                let key = watchKey
                guard let takeover, let threadID = key.threadID, let hostID = key.hostDeviceID,
                    let sessionID = key.remoteSessionID, key.isWatched, key.pixelWidth >= 64, key.pixelHeight >= 64
                else {
                    if let takeover, let threadID = key.threadID {
                        takeover.removePreviewInterest(for: key.surfaceID, in: threadID)
                    }
                    return
                }
                takeover.setPreviewInterest(
                    for: key.surfaceID, in: threadID, hostDeviceID: hostID, remoteSessionID: sessionID,
                    pixelWidth: key.pixelWidth, pixelHeight: key.pixelHeight)
            }
            .onDisappear {
                if let takeover, let threadID {
                    takeover.removePreviewInterest(for: surface.id, in: threadID)
                }
            }
            .task(id: surface.previewJPEG) {
                guard streamedImage == nil else { return }
                guard let data = surface.previewJPEG, !data.isEmpty else {
                    if legacySurfaceID == surface.id { legacyImage = nil }
                    return
                }
                let decoded = await Task.detached(priority: .utility) {
                    AskTakeoverDecoder.decodeJPEG(data)
                }.value
                guard !Task.isCancelled else { return }
                let isFirst = legacySurfaceID != surface.id || legacyImage == nil
                if isFirst, decoded != nil {
                    withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                        legacySurfaceID = surface.id
                        legacyImage = decoded
                    }
                } else {
                    legacySurfaceID = surface.id
                    legacyImage = decoded
                }
            }
    }
}
