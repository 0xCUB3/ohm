import SwiftUI

/// Safari-native interactive Live Page view for remote Ask handoff and remote agent tabs/apps.
///
/// - **macOS**: rendered as an in-window overlay morphing cleanly with `DesignMotion.entranceScale` (never a new window).
///   Supports click, right-click, drag, scroll, keyboard + IME text, `Cmd-V` as text, and `Esc` to close.
/// - **iPadOS**: presented in a page sheet.
/// - **iOS**: presented in a full-screen cover.
///   Supports tap = click, double-tap, long-press = right-click, 1-finger drag, 2-finger scroll,
///   local pinch-zoom, system paste control, and software keyboard when a text field is focused.
struct OrbitAskTakeoverView: View {
    // MARK: - Variables

    let request: AskTakeoverRequest
    let controller: AskTakeoverController
    let ask: AskSessionStore
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var wantsKeyboard = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    private var thread: BrowserAskThread? { ask.thread(request.chatID) }
    private var showsResume: Bool {
        !controller.isWaitingApproval && (request.isManualTakeover || thread?.leaseHeldByUser == true)
    }
    private var headerTitle: String {
        let host = controller.siteHost.isEmpty ? request.siteHost : controller.siteHost
        if !host.isEmpty { return host }
        return controller.title.isEmpty ? request.title : controller.title
    }
    private var macName: String { controller.hostName.isEmpty ? request.hostName : controller.hostName }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            chromeBar
            Divider()
            stage
        }
        .background(OrbitAskTakeoverSurface.background)
        .task(id: request.id) {
            controller.start(request, viewportSize: CGSize(width: 1100, height: 760))
        }
        .onDisappear {
            Task { await controller.stop(personDone: false) }
        }
    }

    // MARK: - Actions - Subviews

    private var chromeBar: some View {
        HStack(spacing: 10) {
            Button(action: closeWithoutResuming) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Close")
            .accessibilityLabel("Close Live Page")

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: headerTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("On \(macName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            #if os(iOS)
                PasteButton(payloadType: String.self) { items in
                    guard let text = items.first, !text.isEmpty else { return }
                    controller.sendInput(AskTakeoverInput(kind: .text, text: text))
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.capsule)
                .controlSize(.small)

                Button {
                    wantsKeyboard.toggle()
                } label: {
                    Image(systemName: wantsKeyboard ? "keyboard.chevron.compact.down" : "keyboard")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(wantsKeyboard ? "Hide Keyboard" : "Show Keyboard")
            #endif

            let pendingSignIn = ask.thread(request.chatID)?.pendingApproval.flatMap {
                $0.asksToSignIn ? $0 : nil
            }
            if controller.isWaitingApproval || pendingSignIn != nil {
                Button("Done") {
                    let fallbackApprovalID = pendingSignIn?.id
                    Task {
                        let stoppedOnHost = await controller.stop(personDone: true)
                        if !stoppedOnHost, let fallbackApprovalID,
                            ask.thread(request.chatID)?.pendingApproval?.id == fallbackApprovalID
                        {
                            ask.answer(fallbackApprovalID, allowed: true)
                        }
                        onDismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(controller.isOpening)
                .accessibilityIdentifier("orbit-takeover-done")
            } else if showsResume {
                Button("Resume") {
                    Task {
                        _ = await controller.stop(personDone: false)
                        ask.handBack(request.chatID)
                        onDismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("orbit-takeover-resume")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var stage: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(colorScheme == .dark ? 0.32 : 0.06)

                if let image = controller.currentImage {
                    OrbitAskTakeoverSurface(
                        image: image,
                        wantsKeyboard: $wantsKeyboard,
                        zoomScale: $zoomScale,
                        lastZoomScale: $lastZoomScale,
                        onInput: { controller.sendInput($0) },
                        onEscape: closeWithoutResuming
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: controller.textInputFocused) { _, focused in
                        if focused { wantsKeyboard = true }
                    }
                } else if controller.isOpening {
                    VStack(spacing: 10) {
                        OrbitQuietProgressRing(size: 20)
                        Text("Connecting to \(macName)…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if let status = controller.statusMessage {
                    ContentUnavailableView {
                        Label("Live Page Unavailable", systemImage: "macwindow.badge.plus")
                    } description: {
                        Text(verbatim: status)
                    } actions: {
                        Button("Close", action: closeWithoutResuming)
                            .buttonStyle(.bordered)
                    }
                }

                if controller.currentImage != nil, controller.isEnded, let status = controller.statusMessage {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle")
                            Text(verbatim: status)
                                .font(.subheadline)
                            Button("Close", action: closeWithoutResuming)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: .capsule)
                        .padding(.bottom, 16)
                    }
                }
            }
            .onChange(of: proxy.size) { _, newSize in
                controller.updateViewport(size: newSize)
            }
        }
    }

    // MARK: - Actions

    private func closeWithoutResuming() {
        Task {
            await controller.stop(personDone: false)
            onDismiss()
        }
    }
}
