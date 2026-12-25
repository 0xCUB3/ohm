import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Inline Remote Surface Deck

/// Shows the live remote browser tabs and app windows driven by a paired Mac for one Ask chat.
/// Actively working surfaces come first; when multiple surfaces exist, a compact pill switcher lets the user flip.
struct OrbitAskRemoteSurfaceDeck: View {
    // MARK: - Variables

    let surfaces: [AskRemoteSurface]
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let hostName: String
    let hostSymbol: String
    var suppressesPreviewForApproval: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedID: UUID?
    @State private var lastWorkingIDs: Set<UUID> = []

    private var orderedSurfaces: [AskRemoteSurface] {
        surfaces.filter(\.isWorking) + surfaces.filter { !$0.isWorking }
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

    /// Mirrors `OrbitApprovalCard.showsRemotePreview` on iOS so the deck yields when the approval card
    /// already shows the live remote page preview and Open Page action for the same turn.
    private var approvalShowsRemotePreview: Bool {
        #if os(iOS)
            guard let approval = thread.turns.last?.approval else { return false }
            let isHumanCheck = approval.kind == .action && approval.signInNeed == .check && !approval.asksToSignIn
            let waitsForPerson = approval.asksToSignIn || isHumanCheck
            let isRemoteCodePrompt = approval.asksToSignIn && approval.signInNeed == .code
            let canOpenRemotePage =
                thread.hostDeviceID != nil && (approval.canTakeover || waitsForPerson) && approval.kind == .action
            return canOpenRemotePage && !isRemoteCodePrompt && !approval.isPayment
        #else
            return false
        #endif
    }

    private var shouldShowDeck: Bool {
        !suppressesPreviewForApproval && !approvalShowsRemotePreview && selectedSurface != nil
    }

    // MARK: - Body

    var body: some View {
        Group {
            if shouldShowDeck, let active = selectedSurface {
                VStack(alignment: .leading, spacing: 8) {
                    if orderedSurfaces.count > 1 {
                        surfaceSwitcher(selected: active)
                    }
                    OrbitAskRemoteSurfaceInlineCard(
                        surface: active,
                        thread: thread,
                        ask: ask,
                        hostName: hostName,
                        hostSymbol: hostSymbol
                    )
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
    }

    // MARK: - Actions - Subviews

    private func surfaceSwitcher(selected: AskRemoteSurface) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(orderedSurfaces) { surface in
                    let isSelected = surface.id == selected.id
                    Button {
                        withAnimation(OhmMotion.resolved(OhmMotion.micro, reduceMotion: reduceMotion)) {
                            selectedID = surface.id
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if surface.isWorking {
                                OrbitQuietProgressRing(size: 10)
                            } else {
                                Image(systemName: surface.kind == .app ? "macwindow" : "globe")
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
                    .tint(isSelected ? .accentColor : .secondary)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}

// MARK: - Inline Remote Surface Card

/// Native inline card previewing one remote browser tab or app window inside an Ask conversation.
struct OrbitAskRemoteSurfaceInlineCard: View {
    // MARK: - Static Variables

    private static let cardCornerRadius: CGFloat = 14
    private static let previewCornerRadius: CGFloat = 10
    private static let badgeSize: CGFloat = 32

    // MARK: - Variables

    let surface: AskRemoteSurface
    let thread: BrowserAskThread
    let ask: AskSessionStore
    let hostName: String
    let hostSymbol: String

    @State private var isPreviewHovered = false

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
    }

    private var previewShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.previewCornerRadius, style: .continuous)
    }

    private var canClose: Bool {
        surface.isAgentTab || surface.kind == .app
    }

    private var openTitle: LocalizedStringKey {
        surface.kind == .app ? "Open window" : "Open browser"
    }

    private var closeTitle: LocalizedStringKey {
        surface.kind == .app ? "Stop Using \(surface.title)" : "Close Tab"
    }

    private var surfaceSymbol: String {
        surface.kind == .app ? "macwindow" : "globe"
    }

    private var isLiveExpanded: Bool {
        thread.isRunning || surface.isWorking
    }

    // MARK: - Body

    var body: some View {
        Group {
            if isLiveExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow
                    previewViewport
                    primaryButton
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
        .padding(isLiveExpanded ? 12 : 10)
        .background(.regularMaterial, in: cardShape)
        .overlay {
            cardShape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
        }
        .contextMenu {
            Group {
                Button(openTitle, systemImage: "macwindow") { openSurface() }
                if thread.isRunning {
                    Button("Stop", systemImage: "stop.fill") { ask.stop(thread.id) }
                }
                if canClose {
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
            ZStack {
                Circle()
                    .fill(.fill.tertiary)
                    .frame(width: Self.badgeSize, height: Self.badgeSize)
                Image(systemName: surfaceSymbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
            }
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

            if thread.isRunning {
                Button {
                    ask.stop(thread.id)
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .accessibilityLabel("Stop")
                .help("Stop")
            } else if canClose {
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

    private var previewViewport: some View {
        Button {
            openSurface()
        } label: {
            OrbitAskRemotePreviewImage(surface: surface, symbolSize: 28, placeholderRingSize: 18)
                .frame(maxWidth: .infinity)
                .aspectRatio(16 / 10, contentMode: .fit)
                .background(.background)
                .clipShape(previewShape)
                .overlay {
                    previewShape.strokeBorder(.primary.opacity(isPreviewHovered ? 0.18 : 0.10), lineWidth: 0.5)
                }
                .contentShape(previewShape)
        }
        .buttonStyle(OrbitFavoriteTileButtonStyle(pressedScale: 0.985))
        #if os(macOS)
            .onHover { inside in
                withAnimation(OhmMotion.hoverFade) { isPreviewHovered = inside }
            }
        #endif
        .accessibilityLabel(openTitle)
        .help(openTitle)
    }

    private var primaryButton: some View {
        Button(action: openSurface) {
            Text(openTitle)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .accessibilityIdentifier("orbit-ask-remote-surface-open")
    }

    // MARK: - Actions - Commands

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

/// Decodes and caches a remote surface's redacted JPEG thumbnail off the main thread.
/// Fades in only for the first frame so live refreshes never flicker.
struct OrbitAskRemotePreviewImage: View {
    // MARK: - Static Variables

    private static let previewCache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 32
        cache.totalCostLimit = 12 * 1024 * 1024
        #if os(iOS)
            NotificationCenter.default.addObserver(
                forName: Notification.Name("UIApplicationDidReceiveMemoryWarningNotification"), object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { Self.previewCache.removeAllObjects() }
            }
        #endif
        return cache
    }()

    // MARK: - Variables

    let surface: AskRemoteSurface
    var symbolSize: CGFloat = 24
    var placeholderRingSize: CGFloat = 18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var decodedImage: CGImage?
    @State private var decodedSurfaceID: UUID?

    // MARK: - Body

    var body: some View {
        let key = surface.previewJPEG.flatMap { data in
            data.isEmpty ? nil : Self.cacheKey(surfaceID: surface.id, data: data)
        }
        let cached = key.flatMap { Self.previewCache.object(forKey: $0) }
        let shown = cached ?? (decodedSurfaceID == surface.id ? decodedImage : nil)
        Color.clear
            .overlay(alignment: shown == nil ? .center : .top) {
                if let shown {
                    Image(decorative: shown, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if surface.isWorking {
                    OrbitQuietProgressRing(size: placeholderRingSize)
                } else {
                    Image(systemName: surface.kind == .app ? "macwindow" : "globe")
                        .font(.system(size: symbolSize))
                        .foregroundStyle(.secondary)
                        .opacity(0.55)
                }
            }
            .clipped()
            .task(id: key) {
                guard let key, let data = surface.previewJPEG, !data.isEmpty else {
                    decodedSurfaceID = surface.id
                    decodedImage = nil
                    return
                }
                if let hit = Self.previewCache.object(forKey: key) {
                    decodedSurfaceID = surface.id
                    decodedImage = hit
                    return
                }
                let decoded = await Task.detached(priority: .utility) {
                    AskTakeoverDecoder.decodeJPEG(data)
                }.value
                guard !Task.isCancelled else { return }
                if let decoded {
                    let cost = max(data.count, decoded.bytesPerRow * decoded.height)
                    Self.previewCache.setObject(decoded, forKey: key, cost: cost)
                }
                let isFirstFrame = decodedSurfaceID != surface.id || decodedImage == nil
                if isFirstFrame, decoded != nil {
                    withAnimation(OhmMotion.resolved(OhmMotion.hoverFade, reduceMotion: reduceMotion)) {
                        decodedSurfaceID = surface.id
                        decodedImage = decoded
                    }
                } else {
                    decodedSurfaceID = surface.id
                    decodedImage = decoded
                }
            }
    }

    // MARK: - Actions

    private static func cacheKey(surfaceID: UUID, data: Data) -> NSString {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        data.withUnsafeBytes { buffer in
            let count = buffer.count
            let step = max(1, count / 64)
            var index = 0
            while index < count {
                hash ^= UInt64(buffer[index])
                hash &*= prime
                index += step
            }
            if count > 1 {
                hash ^= UInt64(buffer[count - 1])
                hash &*= prime
            }
        }
        return "\(surfaceID.uuidString)-\(data.count)-\(String(hash, radix: 16))" as NSString
    }
}
