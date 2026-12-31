import OhmDeviceLink
import SwiftUI

extension EnvironmentValues {
    /// The browser window a view is in, so what it opens in the viewer comes up there.
    @Entry var liveSessionWindowID: UUID? = nil
}

// MARK: - Canvas

/// Where the picture lies in the view that shows it, measured from the view's top left.
struct OrbitLiveCanvas: Equatable {
    enum ZoomMode {
        case fit
        case actual
        case manual
        /// On the field being typed in, until the keyboard goes.
        case typing
    }

    /// How much of the view's top and bottom something else lies over: the pill that stays, and the keyboard.
    struct Cover: Equatable {
        var top: CGFloat = 0
        var bottom: CGFloat = 0
    }

    // MARK: - Static Variables

    static let zooms: ClosedRange<CGFloat> = 1...4
    /// How large a point of the other Mac has to be here for its text to read well.
    private static let legibleScale: CGFloat = 0.8
    /// More than this shows too little of a form around its field.
    private static let largestTypingZoom: CGFloat = 2.6

    // MARK: - Variables

    var view = CGSize.zero
    var picture = CGSize(width: 1280, height: 800)
    var cover = Cover()
    /// How many times the size that fits the whole picture it is shown at.
    private(set) var zoom: CGFloat = 1
    /// How far its middle is from the open part's.
    private(set) var pan = CGSize.zero

    /// The part of the view nothing lies over.
    private var open: CGRect {
        CGRect(x: 0, y: cover.top, width: view.width, height: max(1, view.height - cover.top - cover.bottom))
    }
    /// The keyboard comes and goes, so it moves the picture and never makes the whole of it smaller.
    var fitted: CGSize {
        let height = max(1, view.height - cover.top)
        let scale = min(view.width / max(1, picture.width), height / max(1, picture.height))
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }
    var rect: CGRect {
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        return CGRect(
            x: open.midX - size.width / 2 + pan.width, y: open.midY - size.height / 2 + pan.height,
            width: size.width, height: size.height)
    }
    /// How far it can move each way before its edge comes into the view.
    private var room: CGSize {
        CGSize(
            width: max(0, (fitted.width * zoom - open.width) / 2),
            height: max(0, (fitted.height * zoom - open.height) / 2))
    }

    // MARK: - Actions

    func pixelSize(scale: CGFloat) -> CGSize {
        CGSize(width: rect.width * scale, height: rect.height * scale)
    }

    /// Where `location` is on the picture, from 0 to 1 each way. Off the picture there is none, or with `clamps` the
    /// nearest edge, as for a drag that leaves it.
    func point(at location: CGPoint, clamps: Bool = false) -> (u: Double, v: Double)? {
        let rect = rect
        guard rect.width > 0, rect.height > 0, clamps || rect.contains(location) else { return nil }
        return (
            min(1, max(0, (location.x - rect.minX) / rect.width)),
            min(1, max(0, (location.y - rect.minY) / rect.height))
        )
    }

    /// Keeps what lies under `location` there while the picture grows or shrinks.
    mutating func zoom(by factor: CGFloat, around location: CGPoint) {
        let next = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, zoom * factor))
        let from = CGPoint(x: location.x - open.midX, y: location.y - open.midY)
        pan.width = from.x - (from.x - pan.width) * next / zoom
        pan.height = from.y - (from.y - pan.height) * next / zoom
        zoom = next
        settle()
    }

    mutating func show(at zoom: CGFloat) {
        self.zoom = max(0.05, zoom)
        settle()
    }

    /// Shows `point` of the picture, from 0 to 1 each way, at `zoom` and in the middle of what is open.
    mutating func show(_ point: CGPoint, at zoom: CGFloat) {
        self.zoom = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, zoom))
        pan = CGSize(
            width: fitted.width * self.zoom * (0.5 - point.x), height: fitted.height * self.zoom * (0.5 - point.y))
        settle()
    }

    /// The zoom that makes text legible of a picture that is `remote` points large on the other Mac.
    func typingZoom(of remote: CGSize) -> CGFloat {
        min(Self.largestTypingZoom, max(1, Self.legibleScale * remote.width / max(1, fitted.width)))
    }

    /// Moves the picture, and answers what is left once its edge is reached.
    mutating func move(by distance: CGSize) -> CGSize {
        let wanted = CGSize(width: pan.width + distance.width, height: pan.height + distance.height)
        pan = wanted
        settle()
        return CGSize(width: wanted.width - pan.width, height: wanted.height - pan.height)
    }

    /// Shows the part of a picture larger than the view that `pointer` is over: its left edge at the view's left, and so
    /// on.
    mutating func follow(_ pointer: CGPoint) {
        guard view.width > 0, view.height > 0 else { return }
        let room = room
        pan = CGSize(
            width: room.width * (1 - 2 * pointer.x / view.width),
            height: room.height * (1 - 2 * (pointer.y - open.minY) / open.height))
        settle()
    }

    mutating func settle() {
        let room = room
        pan.width = min(room.width, max(-room.width, pan.width))
        pan.height = min(room.height, max(-room.height, pan.height))
    }
}

/// How a finger drives the remote pointer on iPhone and iPad. Hardware mice and trackpads always target directly.
enum OrbitLiveTouchMode: Equatable {
    case touchpad
    case direct
}

/// What the platform's surface lays out and lets through. It changes with the session, never with a frame.
struct OrbitLiveSurfaceState: Equatable {
    let picture: CGSize
    let remote: CGSize
    /// Whether the Control grant is active on the session.
    let isControlling: Bool
    /// Whether live input may be sent right now (grant active, live picture, not reconnecting).
    let acceptsInput: Bool
    /// Whether anything is up to look at.
    let isShown: Bool
    let hasPicture: Bool
    let showsRemoteCursor: Bool
    let isPillHovered: Bool
    /// Whether it is a page Ask handed over, which a finger scrolls as it would any page once it is zoomed.
    var isHandoff = false
    /// Where the field being typed in is on the picture, when the other Mac says.
    var field: CGPoint?
    /// Normalized `[0, 1]` bounds of the focused field on the picture, when the host reports them.
    var fieldRect: CGRect? = nil
    /// What kind of text field has the focus on the host.
    var fieldKind: TakeoverFieldKind? = nil
    /// True when macOS secure input blocks typing into a non-page field on the host.
    var fieldBlocked = false
    /// The host-reported origin of the browser page being viewed or controlled.
    var siteOrigin: String? = nil
    /// How much of the top, below the safe area, the controls that stay take up.
    var controlsHeight: CGFloat = 0
    /// How a finger drives the remote pointer on iPhone and iPad.
    var touchMode: OrbitLiveTouchMode = .direct
    /// The remote simulator or emulator's name, when viewing a `.device` surface on iPhone or iPad.
    var deviceName: String? = nil
    let mac: String
}

// MARK: - Viewer

/// A page Ask handed over, or another Mac's screen, over the whole room it is given.
///
/// The picture has it all. One small pill holds the controls. It goes away on its own over a screen, and stays over a
/// page Ask handed over, where the person has to find Done.
struct OrbitAskTakeoverView: View {
    // MARK: - Types

    private struct PillRest: Equatable {
        let wakes: Int
        let stays: Bool
    }

    private struct PasswordLoadKey: Equatable {
        let origin: String?
        let isPrivate: Bool
        let lockedSpaces: Set<UUID>
    }

    // MARK: - Static Variables

    #if os(macOS)
        private static let pillHeight: CGFloat = 36
    #else
        private static let pillHeight: CGFloat = 44
    #endif
    private static let pillInset: CGFloat = 10
    private static let pillGap: CGFloat = 6

    // MARK: - Variables

    let session: AskLiveSession
    let controller: AskTakeoverController
    let ask: AskSessionStore
    let browser: BrowserStore
    let spaceAccess: BrowserSpaceAccessController
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.ohmAccent) private var ohmAccent
    @State private var passwords: OrbitLivePasswords
    @State private var wantsKeyboard = false
    @State private var zoomMode = OrbitLiveCanvas.ZoomMode.fit
    @State private var touchMode = OrbitLiveTouchMode.touchpad
    @State private var fullScreenToggle = 0
    @State private var isPillShown = true
    @State private var isPillHovered = false
    @State private var isAtTopEdge = false
    @State private var didShowReleaseHint = false
    @State private var wakes = 0

    private var request: AskTakeoverRequest? { if case .handoff(let request) = session { request } else { nil } }
    private var isLive: Bool { controller.phase == .live || controller.phase == .switching }
    private var mac: String { session.hostName }
    /// Watching keeps the way to take control in sight, since clicks do nothing until then.
    private var showsPill: Bool { isPillShown || session.isHandoff || !controller.isControlling }

    private var isConfirmingSignIn: Bool {
        guard let request else { return false }
        if controller.isWaitingApproval { return true }
        guard let thread = ask.thread(request.chatID) else { return false }
        switch request.target {
        case .approval(let approvalID):
            return thread.turns.last?.pendingApprovals.contains { $0.id == approvalID && $0.waitsForPerson } == true
        case .surface(let id):
            return thread.turns.last?.pendingApprovals.contains { $0.waitsForPerson && $0.tabID == id } == true
        case .chat:
            guard let tabID = thread.boundTabID else { return false }
            return thread.turns.last?.pendingApprovals.contains { $0.waitsForPerson && $0.tabID == tabID } == true
        }
    }
    #if os(iOS)
        /// The simulator it shows, when it shows one. On Mac, remote simulators open in `OrbitDeviceDockView`.
        private var device: AskRemoteSurface? { session.remoteDevice }
    #endif
    private var offersResume: Bool {
        guard let request, !controller.isWaitingApproval else { return false }
        return request.isManualTakeover || ask.thread(request.chatID)?.leaseHeldByUser == true
    }

    // MARK: - Initializers

    init(
        session: AskLiveSession, controller: AskTakeoverController, ask: AskSessionStore, browser: BrowserStore,
        spaceAccess: BrowserSpaceAccessController, onDismiss: @escaping () -> Void
    ) {
        (self.session, self.controller, self.ask, self.onDismiss) = (session, controller, ask, onDismiss)
        (self.browser, self.spaceAccess) = (browser, spaceAccess)
        _passwords = State(initialValue: OrbitLivePasswords(browser: browser, spaceAccess: spaceAccess))
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            OrbitAskTakeoverSurface(
                controller: controller,
                passwords: browser.isPrivateBrowsing ? nil : passwords,
                state: OrbitLiveSurfaceState(
                    picture: controller.pictureSize, remote: controller.remoteSize,
                    isControlling: controller.isControlling, acceptsInput: controller.acceptsInput, isShown: isLive,
                    hasPicture: controller.hasPicture && controller.phase == .live,
                    showsRemoteCursor: controller.source?.kind == .display && !controller.isReconnecting,
                    isPillHovered: isPillHovered, isHandoff: session.isHandoff, field: controller.textInputPoint,
                    fieldRect: controller.textInputRect, fieldKind: controller.textInputKind,
                    fieldBlocked: controller.textInputBlocked, siteOrigin: controller.siteOrigin,
                    controlsHeight: session.isHandoff ? Self.pillInset + Self.pillHeight + Self.pillGap : 0,
                    touchMode: session.remoteDevice != nil || session.isHandoff ? .direct : touchMode,
                    deviceName: session.remoteDevice?.title, mac: mac),
                wantsKeyboard: $wantsKeyboard, zoomMode: $zoomMode,
                fullScreenToggle: fullScreenToggle,
                onTopEdge: { isAtTopEdge = $0 },
                onTap: {
                    wake()
                    controller.showWatchOnlyHint()
                }, onEscape: close
            )
            // It lays itself out around the keyboard, which it zooms in above.
            .ignoresSafeArea()
            .opacity(controller.isReconnecting ? 0.65 : 1)
            .animation(
                OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: controller.isReconnecting
            )
            #if os(macOS)
                .onChange(
                    of: controller.acceptsInput, initial: true
                ) { _, captures in
                    guard captures, !didShowReleaseHint else { return }
                    didShowReleaseHint = true
                    controller.showReleaseHint()
                }
            #endif
            if !isLive || !controller.hasPicture || controller.phase == .switching {
                status
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        if controller.phase == .switching && controller.hasPicture {
                            Color.black.opacity(0.45)
                        }
                    }
            }
            if isLive { controls }
        }
        .environment(\.colorScheme, .dark)
        .task(id: session.id) { controller.start(session) }
        .task(
            id: PasswordLoadKey(
                origin: controller.siteOrigin, isPrivate: browser.isPrivateBrowsing,
                lockedSpaces: spaceAccess.lockedSpaceIDs)
        ) {
            await passwords.load(for: browser.isPrivateBrowsing ? nil : controller.siteOrigin)
        }
        .onDisappear { Task { await controller.stop(session.id) } }
        .onChange(of: controller.textInputFocused) { _, isFocused in
            if isFocused && controller.acceptsInput { wantsKeyboard = true }
        }
        .onChange(of: controller.acceptsInput) { _, controls in if !controls { wantsKeyboard = false } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { controller.background(session.id) }
            if phase == .inactive { controller.releaseInputs(discardPending: true) }
            if phase == .active { controller.refresh() }
        }
        .accessibilityIdentifier("orbit-live-viewer")
    }

    // MARK: - Actions - Controls

    private var controls: some View {
        ZStack(alignment: .top) {
            pill
                .opacity(showsPill ? 1 : 0)
                .scaleEffect(showsPill || reduceMotion ? 1 : OhmMotion.entranceScale, anchor: .top)
                .allowsHitTesting(showsPill)
                .accessibilityHidden(!showsPill)
            #if os(iOS)
                if !showsPill {
                    Button(action: wake) {
                        Capsule().fill(.white.opacity(0.55))
                            .overlay { Capsule().strokeBorder(.black.opacity(0.25), lineWidth: 0.5) }
                            .frame(width: 36, height: 5)
                            .frame(width: 96, height: 44, alignment: .top)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show Controls")
                    .transition(.opacity)
                }
            #endif
            if let notice = controller.isAwaitingControl
                ? String(localized: "Waiting for someone at \(mac)…") : controller.notice
            {
                Text(verbatim: notice)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .modifier(OrbitLiveGlass(shape: .rect(cornerRadius: 18, style: .continuous)))
                    .padding(.top, Self.pillHeight + Self.pillGap)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
            } else if controller.hostScreenRecordingMissing {
                Text("Screen Recording is off on \(mac). Turn it on and reopen Ohm there to see displays and windows.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .modifier(OrbitLiveGlass(shape: .rect(cornerRadius: 18, style: .continuous)))
                    .padding(.top, Self.pillHeight + Self.pillGap)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
            }
        }
        .padding(.top, Self.pillInset)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: isPillShown)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: controller.notice)
        .animation(
            OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: controller.isAwaitingControl
        )
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: controller.isControlling)
        .onAppear(perform: wake)
        .task(
            id: PillRest(
                wakes: wakes, stays: isPillHovered || voiceOver || controller.isReconnecting || !controller.hasPicture)
        ) {
            if voiceOver || controller.isReconnecting || !controller.hasPicture { isPillShown = true }
            guard !isPillHovered, !voiceOver, !controller.isReconnecting, controller.hasPicture,
                (try? await Task.sleep(for: .seconds(2))) != nil
            else { return }
            isPillShown = false
        }
        // Only a pointer that rests at the top is after the pill. One on its way through is after the menu bar there.
        .task(id: isAtTopEdge) {
            guard isAtTopEdge, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
            wake()
        }
    }

    private var pill: some View {
        // On an iPhone every point goes to the site's or device's name.
        HStack(spacing: session.isHandoff && horizontalSizeClass == .compact ? 1 : Self.pillGap) {
            if isConfirmingSignIn || offersResume { control("Close", symbol: "xmark", action: close) }
            if controller.isReconnecting {
                Text("Reconnecting…").font(.callout).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 6)
            } else if !session.isHandoff {
                sourceMenu
            } else {
                #if os(iOS)
                    if let device {
                        HStack(spacing: 4) {
                            Image(systemName: device.symbol).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            Text(verbatim: device.title)
                                .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                            if horizontalSizeClass == .regular {
                                Text(verbatim: mac)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                            }
                        }
                        .padding(.horizontal, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(String(localized: "\(device.title) on \(mac)"))
                        .accessibilityIdentifier("orbit-live-device-title")
                    } else if let site = controller.siteHost {
                        // The end of a site's name says whose it is.
                        Text(verbatim: site)
                            .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.head).padding(.horizontal, 4)
                            .accessibilityLabel("Site").accessibilityValue(Text(verbatim: site))
                            .accessibilityIdentifier("orbit-live-site")
                    }
                #else
                    if let site = controller.siteHost {
                        // The end of a site's name says whose it is.
                        Text(verbatim: site)
                            .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.head).padding(.horizontal, 4)
                            .accessibilityLabel("Site").accessibilityValue(Text(verbatim: site))
                            .accessibilityIdentifier("orbit-live-site")
                    }
                #endif
            }
            #if os(iOS)
                if let device {
                    if !controller.isControlling {
                        control(
                            "Allow Control", symbol: "hand.tap", showsTitle: horizontalSizeClass != .compact
                        ) { controller.setControlling(true) }
                    }
                    deviceButtons(for: device)
                } else if !session.isHandoff || horizontalSizeClass != .compact || !controller.isControlling {
                    controlToggle
                }
                if device == nil && !session.isHandoff && controller.isControlling {
                    control(
                        touchMode == .touchpad ? "Direct Touch" : "Touchpad",
                        symbol: touchMode == .touchpad ? "hand.draw" : "hand.tap",
                        isOn: touchMode == .touchpad
                    ) { touchMode = touchMode == .touchpad ? .direct : .touchpad }
                }
                if horizontalSizeClass == .regular || zoomMode != .fit { sizeControl }
                // Watching leaves the room to Take Control.
                if controller.isControlling {
                    // The system's own button, since any other way to the clipboard asks the person first.
                    PasteButton(payloadType: String.self) { texts in
                        if let text = texts.first { controller.sendText(text) }
                        wake()
                    }
                    .labelStyle(.iconOnly).buttonBorderShape(.capsule).tint(.gray)
                    .disabled(!controller.acceptsInput)
                    .accessibilityLabel("Send Clipboard")
                    control(
                        wantsKeyboard ? "Hide Keyboard" : "Show Keyboard",
                        symbol: wantsKeyboard ? "keyboard.chevron.compact.down" : "keyboard", isOn: wantsKeyboard
                    ) { wantsKeyboard.toggle() }
                    .disabled(!controller.acceptsInput)
                }
            #else
                controlToggle
                sizeControl
                control("Full Screen", symbol: "arrow.up.left.and.arrow.down.right") { fullScreenToggle &+= 1 }
                control("Send Clipboard", symbol: "doc.on.clipboard") {
                    switch OrbitAskTakeoverSurface.clipboardRead {
                    case .text(let text): controller.sendText(text)
                    case .concealed:
                        controller.tell(String(localized: "Skipped concealed clipboard item."))
                    case .empty: break
                    }
                }
                .disabled(!controller.acceptsInput)
            #endif
            doneButton
        }
        .padding(.horizontal, 4)
        .frame(height: Self.pillHeight)
        // A long site gives way so the rest of the pill keeps its size.
        .fixedSize(horizontal: !session.isHandoff, vertical: true)
        .modifier(OrbitLiveGlass(shape: .capsule, isOverPage: session.isHandoff))
        .padding(.horizontal, session.isHandoff ? Self.pillInset : 0)
        .onHover { isPillHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-live-pill")
    }

    #if os(iOS)
        /// What a phone has beside its screen, which no click on the picture reaches.
        @ViewBuilder private func deviceButtons(for device: AskRemoteSurface) -> some View {
            Group {
                if device.hasBackButton {
                    control("Back", symbol: "chevron.backward") { controller.sendInputs(AskTakeoverInput.deviceBack) }
                }
                control("Home", symbol: "house") { controller.sendInputs(AskTakeoverInput.deviceHome) }
            }
            .disabled(!controller.acceptsInput)
        }
    #endif

    private var controlToggle: some View {
        control(
            controller.isControlling ? "Only Watch" : "Take Control",
            symbol: controller.isControlling ? "cursorarrow.motionlines" : "eye",
            isOn: controller.isControlling, showsTitle: horizontalSizeClass != .compact || !controller.isControlling
        ) { controller.setControlling(!controller.isControlling) }
        .disabled(controller.isAwaitingControl)
        .accessibilityValue(controller.isControlling ? Text("Controlling") : Text("Watching"))
    }

    private var sizeControl: some View {
        control(
            zoomMode != .fit ? "Fit" : "Actual Size",
            symbol: zoomMode != .fit ? "arrow.down.right.and.arrow.up.left" : "aspectratio"
        ) { zoomMode = zoomMode == .fit ? .actual : .fit }
    }

    /// Done with Ask's page means what the chat waits for: that the person signed in, or that Ask may go on.
    @ViewBuilder private var doneButton: some View {
        Group {
            if isConfirmingSignIn {
                Button("Done") { finish(personDone: true) }
                    .tint(ohmAccent)
                    .accessibilityIdentifier("orbit-takeover-done")
            } else if offersResume {
                Button("Resume", action: resume).accessibilityIdentifier("orbit-takeover-resume")
            } else {
                Button("Done", action: close).accessibilityIdentifier("orbit-live-done")
            }
        }
        .fontWeight(.semibold)
        .buttonStyle(OrbitLivePillButtonStyle(height: Self.pillHeight - 8, isWide: true))
    }

    private var sourceMenu: some View {
        Menu {
            Group {
                sourceSection("Displays", kind: .display)
                sourceSection("Windows", kind: .window)
                sourceSection("Browser Tabs", kind: .tab)
                Divider()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    controller.refreshSources()
                    wake()
                }
            }
            .labelStyle(.titleAndIcon)
        } label: {
            HStack(spacing: 4) {
                if let source = controller.source { Image(systemName: source.kind.symbol) }
                Text(verbatim: controller.source?.name ?? mac)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: horizontalSizeClass == .compact ? 90 : 120)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .buttonStyle(
            OrbitLivePillButtonStyle(height: Self.pillHeight - 8, isWide: true)
        )
        .disabled(controller.phase != .live || controller.refreshing || controller.isReconnecting)
        .accessibilityLabel("Source")
        .accessibilityValue(Text(verbatim: controller.source?.name ?? mac))
    }

    @ViewBuilder
    private func sourceSection(_ title: LocalizedStringKey, kind: AskScreenSource.Kind) -> some View {
        let sources = controller.sources.filter { $0.kind == kind }
        if !sources.isEmpty {
            Section {
                ForEach(sources) { source in
                    Button {
                        controller.show(source)
                        wake()
                    } label: {
                        Label(
                            String(source.name.prefix(60)),
                            systemImage: source == controller.source ? "checkmark" : kind.symbol)
                        if !source.detail.isEmpty, source.detail != source.name { Text(verbatim: source.detail) }
                    }
                }
                .labelStyle(.titleAndIcon)
            } header: {
                Label(title, systemImage: kind.symbol).labelStyle(.titleAndIcon)
            }
        }
    }

    private func control(
        _ title: LocalizedStringKey, symbol: String, isOn: Bool = false, showsTitle: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
            wake()
        } label: {
            let label = Label(title, systemImage: symbol).contentTransition(.symbolEffect(.replace))
            if showsTitle {
                label.labelStyle(.titleAndIcon)
            } else {
                label.labelStyle(.iconOnly)
            }
        }
        .buttonStyle(OrbitLivePillButtonStyle(height: Self.pillHeight - 8, isWide: showsTitle, isOn: isOn))
        .help(Text(title))
    }

    // MARK: - Actions - Status

    @ViewBuilder private var status: some View {
        switch controller.phase {
        case .stopped(let problem):
            ContentUnavailableView {
                Label(problem.title, systemImage: problem.symbol).foregroundStyle(.primary)
            } description: {
                VStack(spacing: 8) {
                    if let detail = problem.detail { Text(verbatim: detail) }
                    if problem.waitCondition != nil {
                        HStack(spacing: 6) {
                            OrbitQuietProgressRing(size: 14)
                            Text("Waiting for \(mac)…").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } actions: {
                HStack {
                    Button(problem.waitCondition != nil ? "Cancel" : "Close", action: close)
                    if offersResume {
                        Button("Resume", action: resume)
                    } else {
                        if problem.canWatchOnly {
                            Button("Watch Only", action: controller.watchOnly)
                        }
                        if problem.isRetryable {
                            Button("Try Again", action: controller.retry).keyboardShortcut(.defaultAction)
                        }
                    }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        case .waitingForApproval:
            if let deviceName = session.remoteDevice?.title {
                waiting(
                    Text("Waiting for approval on \(mac)…"),
                    detail: Text("Approve access to \(deviceName) in Ohm on \(mac)."),
                    offersCancel: true)
            } else {
                waiting(
                    Text("Waiting for someone at \(mac)…"),
                    detail: Text("Approve control in Ohm on \(mac) with Touch ID or its password."),
                    offersCancel: true)
            }
        case .idle, .connecting:
            if let deviceName = session.remoteDevice?.title {
                waiting(Text("Opening \(deviceName)…"), offersCancel: true)
            } else {
                waiting(Text("Connecting to \(mac)…"), offersCancel: true)
            }
        case .live:
            VStack(spacing: 12) {
                Text("Choose a source above to continue.").font(.headline)
            }
        case .switching:
            waiting(Text("Switching sources…"), offersCancel: true)
        }
    }

    private func waiting(_ title: Text, detail: Text? = nil, offersCancel: Bool) -> some View {
        VStack(spacing: 12) {
            OrbitQuietProgressRing(size: 20)
            title.font(.headline)
            if let detail {
                detail.font(.subheadline).foregroundStyle(.secondary)
            }
            if offersCancel {
                Button("Cancel", action: close).buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
    }

    // MARK: - Actions

    private func wake() {
        isPillShown = true
        wakes &+= 1
    }

    private func close() { finish(personDone: false) }

    private func finish(personDone: Bool) {
        Task {
            await controller.stop(session.id, personDone: personDone)
            onDismiss()
        }
    }

    private func resume() {
        guard let request else { return }
        Task {
            await controller.stop(session.id)
            ask.handBack(request.chatID)
            onDismiss()
        }
    }
}

extension AskScreenSource.Kind {
    fileprivate var symbol: String {
        switch self {
        case .display: "display"
        case .window: "macwindow"
        case .tab: "globe"
        }
    }
}

/// The glass the viewer's controls lie on.
private struct OrbitLiveGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    /// Whether a page moves under it, which is often white and would wash the controls out.
    var isOverPage = false

    func body(content: Content) -> some View {
        #if os(macOS)
            content.orbitFloatingSurface(in: shape, prominence: .pill, interactive: true)
        #else
            content.glassEffect(
                isOverPage ? .regular.tint(.black.opacity(0.5)).interactive() : .regular.interactive(),
                in: shape)
        #endif
    }
}

private struct OrbitLivePillButtonStyle: ButtonStyle {
    let height: CGFloat
    var isWide = false
    var isOn = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height > 32 ? 16 : 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, isWide ? 10 : 0)
            .frame(minWidth: height, minHeight: height, maxHeight: height)
            .background(
                .primary.opacity(configuration.isPressed ? 0.2 : isHovered && isEnabled ? 0.12 : isOn ? 0.1 : 0),
                in: .capsule
            )
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovered = $0 }
    }
}

// MARK: - Entry Point

/// Opens another Mac's screen in the window it is in.
struct OrbitViewScreenButton: View {
    // MARK: - Variables

    let macID: UUID
    let macName: String
    /// Whether to name the Mac, where nothing around it does.
    var namesMac = false

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.liveSessionWindowID) private var windowID

    // MARK: - Body

    var body: some View {
        Button(
            namesMac ? String(localized: "View \(macName)’s Screen") : String(localized: "View Screen"),
            systemImage: "display"
        ) {
            ohm?.activate().ask.takeover.viewScreen(of: macID, named: macName, in: windowID)
        }
    }
}

/// One-click Screen Share control for paired Macs: opens directly only when a single Mac is paired,
/// otherwise presents a picker listing all paired Macs so the person chooses which Mac to view.
struct OrbitViewScreensButton: View {
    // MARK: - Variables

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.liveSessionWindowID) private var windowID

    private var pairedMacs: [BrowserLinkedDevice] {
        ohm?.intelligence?.deviceLink.pairedMacs ?? []
    }

    // MARK: - Body

    var body: some View {
        if pairedMacs.count == 1, let mac = pairedMacs.first, mac.isReachable {
            Button {
                ohm?.activate().ask.takeover.viewScreen(of: mac.id, named: mac.name, in: windowID)
            } label: {
                Label(String(localized: "View \(mac.name)’s Screen"), systemImage: "display")
            }
            .labelStyle(.iconOnly)
            .help(String(localized: "View \(mac.name)’s Screen"))
            .accessibilityLabel(String(localized: "View \(mac.name)’s Screen"))
            .accessibilityIdentifier("orbit-view-screen-button")
        } else if pairedMacs.count > 1, pairedMacs.contains(where: \.isReachable) {
            Menu {
                OrbitViewScreensMenu(macs: pairedMacs)
            } label: {
                Label("View Screen", systemImage: "display")
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .help(String(localized: "View Screen"))
            .accessibilityLabel(String(localized: "View Screen"))
            .accessibilityIdentifier("orbit-view-screen-button")
        }
    }
}

/// Native menu rows listing paired Macs for Screen Share, with online Macs enabled first and offline Macs disabled.
struct OrbitViewScreensMenu: View {
    // MARK: - Variables

    let macs: [BrowserLinkedDevice]

    @Environment(OhmIntelligenceHost.self) private var ohm: OhmIntelligenceHost?
    @Environment(\.liveSessionWindowID) private var windowID

    private var orderedMacs: [BrowserLinkedDevice] {
        let connected = macs.filter(\.isConnected)
        let reachable = macs.filter { $0.isReachable && !$0.isConnected }
        let offline = macs.filter { !$0.isReachable }
        return connected + reachable + offline
    }

    // MARK: - Body

    var body: some View {
        ForEach(orderedMacs) { mac in
            Button {
                ohm?.activate().ask.takeover.viewScreen(of: mac.id, named: mac.name, in: windowID)
            } label: {
                Label(
                    mac.isReachable ? mac.name : String(localized: "\(mac.name) (Offline)"),
                    systemImage: mac.symbol)
            }
            .disabled(!mac.isReachable)
        }
        .labelStyle(.titleAndIcon)
    }
}
