import SwiftUI

extension EnvironmentValues {
    /// The browser window a view is in, so what it opens in the viewer comes up there.
    @Entry var liveSessionWindowID: UUID? = nil
}

// MARK: - Canvas

/// Where the picture lies in the view that shows it, measured from the view's top left.
struct OrbitLiveCanvas: Equatable {
    enum ZoomMode { case fit, actual, manual }

    // MARK: - Static Variables

    static let zooms: ClosedRange<CGFloat> = 1...4

    // MARK: - Variables

    var view = CGSize.zero
    var picture = CGSize(width: 1280, height: 800)
    /// How many times the size that fits the whole picture it is shown at.
    private(set) var zoom: CGFloat = 1
    /// How far its middle is from the view's.
    private(set) var pan = CGSize.zero

    var fitted: CGSize {
        let scale = min(view.width / max(1, picture.width), view.height / max(1, picture.height))
        return CGSize(width: picture.width * scale, height: picture.height * scale)
    }
    var rect: CGRect {
        let size = CGSize(width: fitted.width * zoom, height: fitted.height * zoom)
        return CGRect(
            x: (view.width - size.width) / 2 + pan.width, y: (view.height - size.height) / 2 + pan.height,
            width: size.width, height: size.height)
    }
    /// How far it can move each way before its edge comes into the view.
    private var room: CGSize {
        CGSize(
            width: max(0, (fitted.width * zoom - view.width) / 2),
            height: max(0, (fitted.height * zoom - view.height) / 2))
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
        let from = CGPoint(x: location.x - view.width / 2, y: location.y - view.height / 2)
        pan.width = from.x - (from.x - pan.width) * next / zoom
        pan.height = from.y - (from.y - pan.height) * next / zoom
        zoom = next
        settle()
    }

    mutating func show(at zoom: CGFloat) {
        self.zoom = max(0.05, zoom)
        settle()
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
            height: room.height * (1 - 2 * pointer.y / view.height))
        settle()
    }

    mutating func settle() {
        let room = room
        pan.width = min(room.width, max(-room.width, pan.width))
        pan.height = min(room.height, max(-room.height, pan.height))
    }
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
    let mac: String
}

// MARK: - Viewer

/// A page Ask handed over, or another Mac's screen, over the whole room it is given.
///
/// The picture has it all. One small pill holds the controls and goes away on its own.
struct OrbitAskTakeoverView: View {
    // MARK: - Types

    private struct PillRest: Equatable {
        let wakes: Int
        let stays: Bool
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
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var wantsKeyboard = false
    @State private var zoomMode = OrbitLiveCanvas.ZoomMode.fit
    @State private var isPillShown = true
    @State private var isPillHovered = false
    @State private var isAtTopEdge = false
    @State private var didShowReleaseHint = false
    @State private var wakes = 0

    private var request: AskTakeoverRequest? { if case .handoff(let request) = session { request } else { nil } }
    private var isLive: Bool { controller.phase == .live || controller.phase == .switching }
    private var mac: String { session.hostName }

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
    private var offersResume: Bool {
        guard let request, !controller.isWaitingApproval else { return false }
        return request.isManualTakeover || ask.thread(request.chatID)?.leaseHeldByUser == true
    }

    // MARK: - Initializers

    init(
        session: AskLiveSession, controller: AskTakeoverController, ask: AskSessionStore,
        onDismiss: @escaping () -> Void
    ) {
        (self.session, self.controller, self.ask, self.onDismiss) = (session, controller, ask, onDismiss)
    }

    // MARK: - Body

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            OrbitAskTakeoverSurface(
                controller: controller,
                state: OrbitLiveSurfaceState(
                    picture: controller.pictureSize, remote: controller.remoteSize,
                    isControlling: controller.isControlling, acceptsInput: controller.acceptsInput, isShown: isLive,
                    hasPicture: controller.hasPicture && controller.phase == .live,
                    showsRemoteCursor: controller.source?.kind == .display && !controller.isReconnecting,
                    isPillHovered: isPillHovered, mac: mac),
                wantsKeyboard: $wantsKeyboard, zoomMode: $zoomMode,
                onTopEdge: { isAtTopEdge = $0 },
                onTap: {
                    wake()
                    controller.showWatchOnlyHint()
                }, onEscape: close
            )
            .ignoresSafeArea(.container)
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
                status.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if isLive { controls }
        }
        .environment(\.colorScheme, .dark)
        .task(id: session.id) { controller.start(session) }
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
                .opacity(isPillShown ? 1 : 0)
                .scaleEffect(isPillShown || reduceMotion ? 1 : OhmMotion.entranceScale, anchor: .top)
                .allowsHitTesting(isPillShown)
                .accessibilityHidden(!isPillShown)
            #if os(iOS)
                if !isPillShown {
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
            if let notice = controller.notice {
                Text(verbatim: notice)
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .modifier(OrbitLiveGlass(shape: .rect(cornerRadius: 18, style: .continuous)))
                    .padding(.top, Self.pillHeight + Self.pillGap)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : OhmMotion.inPlaceTransition)
            }
        }
        .padding(.top, Self.pillInset)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: isPillShown)
        .animation(OhmMotion.resolved(OhmMotion.chrome, reduceMotion: reduceMotion), value: controller.notice)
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
        HStack(spacing: Self.pillGap) {
            if controller.isReconnecting {
                Text("Reconnecting…").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 6)
            } else if !session.isHandoff {
                sourceMenu
            }
            control(
                controller.isControlling ? "Only Watch" : "Take Control",
                symbol: controller.isControlling ? "cursorarrow.motionlines" : "eye",
                isOn: controller.isControlling, showsTitle: horizontalSizeClass != .compact
            ) { controller.setControlling(!controller.isControlling) }
            .accessibilityValue(controller.isControlling ? Text("Controlling") : Text("Watching"))
            #if os(iOS)
                if horizontalSizeClass == .regular { sizeControl }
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
            #else
                sizeControl
                control("Send Clipboard", symbol: "doc.on.clipboard") {
                    if let text = OrbitAskTakeoverSurface.clipboardText { controller.sendText(text) }
                }
                .disabled(!controller.acceptsInput)
            #endif
            if isConfirmingSignIn || offersResume { control("Close", symbol: "xmark", action: close) }
            doneButton
        }
        .padding(.horizontal, 4)
        .frame(height: Self.pillHeight)
        .fixedSize()
        .modifier(OrbitLiveGlass(shape: .capsule))
        .onHover { isPillHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orbit-live-pill")
    }

    private var sizeControl: some View {
        control(
            zoomMode != .fit ? "Fit" : "Actual Size",
            symbol: zoomMode != .fit ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        ) { zoomMode = zoomMode == .fit ? .actual : .fit }
    }

    /// Done with Ask's page means what the chat waits for: that the person signed in, or that Ask may go on.
    @ViewBuilder private var doneButton: some View {
        Group {
            if isConfirmingSignIn {
                Button("Done") { finish(personDone: true) }
                    .tint(.accentColor)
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
                if let detail = problem.detail { Text(verbatim: detail) }
            } actions: {
                HStack {
                    Button("Close", action: close)
                    if offersResume {
                        Button("Resume", action: resume)
                    } else {
                        Button("Try Again", action: controller.retry).keyboardShortcut(.defaultAction)
                    }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        case .waitingForApproval:
            waiting(Text("Waiting for approval on \(mac)…"), offersCancel: true)
        case .idle, .connecting:
            waiting(Text("Connecting to \(mac)…"), offersCancel: true)
        case .live:
            VStack(spacing: 12) {
                Text("Choose a source to continue.").font(.headline)
                if !session.isHandoff { sourceMenu.modifier(OrbitLiveGlass(shape: .capsule)) }
            }
        case .switching:
            waiting(Text("Switching sources…"), offersCancel: true)
        }
    }

    private func waiting(_ title: Text, offersCancel: Bool) -> some View {
        VStack(spacing: 12) {
            OrbitQuietProgressRing(size: 20)
            title.font(.headline)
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

    func body(content: Content) -> some View {
        #if os(macOS)
            content.orbitFloatingSurface(in: shape, prominence: .pill, interactive: true)
        #else
            content.glassEffect(.regular.interactive(), in: shape)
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
