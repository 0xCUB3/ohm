import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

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
    #if os(iOS)
        @State private var wantsKeyboard = false
        @State private var zoomScale: CGFloat = 1.0
        @State private var lastZoomScale: CGFloat = 1.0
    #endif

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
        .background(surfaceBackground)
        .task(id: request.id) {
            controller.start(request, viewportSize: CGSize(width: 1100, height: 760))
        }
        .onDisappear {
            Task { await controller.stop(personDone: false) }
        }
    }

    // MARK: - Actions - Subviews

    private var surfaceBackground: Color {
        #if os(macOS)
            Color(nsColor: .windowBackgroundColor)
        #else
            Color(uiColor: .systemBackground)
        #endif
    }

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

            if controller.isWaitingApproval {
                Button("Done") {
                    Task {
                        await controller.stop(personDone: true)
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
                        await controller.stop(personDone: false)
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
                    #if os(macOS)
                        TakeoverMacCanvas(
                            image: image,
                            onInput: { controller.sendInput($0) },
                            onEscape: closeWithoutResuming
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    #else
                        TakeoverIOSCanvas(
                            image: image,
                            wantsKeyboard: $wantsKeyboard,
                            zoomScale: $zoomScale,
                            lastZoomScale: $lastZoomScale,
                            onInput: { controller.sendInput($0) }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onChange(of: controller.textInputFocused) { _, focused in
                            if focused { wantsKeyboard = true }
                        }
                    #endif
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

// MARK: - macOS Interactive Canvas

#if os(macOS)
    private struct TakeoverMacCanvas: NSViewRepresentable {
        let image: CGImage
        let onInput: (AskTakeoverInput) -> Void
        let onEscape: () -> Void

        func makeNSView(context: Context) -> TakeoverNSView {
            let view = TakeoverNSView()
            view.onInput = onInput
            view.onEscape = onEscape
            view.image = image
            return view
        }

        func updateNSView(_ nsView: TakeoverNSView, context: Context) {
            nsView.onInput = onInput
            nsView.onEscape = onEscape
            nsView.image = image
        }
    }

    private final class TakeoverNSView: NSView, @preconcurrency NSTextInputClient {
        // MARK: - Variables

        var image: CGImage? {
            didSet { needsDisplay = true }
        }
        var onInput: ((AskTakeoverInput) -> Void)?
        var onEscape: (() -> Void)?

        private var trackingArea: NSTrackingArea?
        private var marked = NSAttributedString()

        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }

        // MARK: - Actions - Lifecycle

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext, let image else { return }
            let rect = renderedImageRect(for: image)
            context.saveGState()
            // Because `isFlipped == true`, flip vertically around `rect` so CGImage draws upright.
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        }

        // MARK: - Actions - Pointer & Scroll

        override func mouseMoved(with event: NSEvent) {
            sendPointer(.pointerMove, event: event, button: nil)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            sendPointer(.pointerDown, event: event, button: 0)
        }

        override func mouseDragged(with event: NSEvent) {
            sendPointer(.pointerMove, event: event, button: 0)
        }

        override func mouseUp(with event: NSEvent) {
            sendPointer(.pointerUp, event: event, button: 0)
        }

        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            sendPointer(.pointerDown, event: event, button: 1)
        }

        override func rightMouseDragged(with event: NSEvent) {
            sendPointer(.pointerMove, event: event, button: 1)
        }

        override func rightMouseUp(with event: NSEvent) {
            sendPointer(.pointerUp, event: event, button: 1)
        }

        override func scrollWheel(with event: NSEvent) {
            let scale: Double = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            onInput?(
                AskTakeoverInput(
                    kind: .scroll,
                    deltaX: Double(event.scrollingDeltaX) * scale,
                    deltaY: Double(event.scrollingDeltaY) * scale,
                    modifiers: Self.modifiers(from: event.modifierFlags)
                )
            )
        }

        // MARK: - Actions - Keyboard & Paste

        override func keyDown(with event: NSEvent) {
            // Escape closes the Live Page overlay.
            if event.keyCode == 53 {
                onEscape?()
                return
            }
            // Cmd-V sends local pasteboard text as a `.text` event without mutating host clipboard.
            if event.modifierFlags.contains(.command),
                event.charactersIgnoringModifiers?.lowercased() == "v"
            {
                if let pasted = NSPasteboard.general.string(forType: .string), !pasted.isEmpty {
                    onInput?(AskTakeoverInput(kind: .text, text: pasted))
                }
                return
            }
            // Control/Command shortcuts or navigation keys go as keyDown events.
            let mods = event.modifierFlags.intersection([.command, .control, .option])
            if !mods.isEmpty || Self.isSpecialKeyCode(event.keyCode) {
                onInput?(
                    AskTakeoverInput(
                        kind: .keyDown,
                        keyCode: event.keyCode,
                        modifiers: Self.modifiers(from: event.modifierFlags),
                        text: event.characters
                    )
                )
                return
            }
            interpretKeyEvents([event])
        }

        override func keyUp(with event: NSEvent) {
            onInput?(
                AskTakeoverInput(
                    kind: .keyUp,
                    keyCode: event.keyCode,
                    modifiers: Self.modifiers(from: event.modifierFlags)
                )
            )
        }

        // MARK: - Actions - NSTextInputClient

        func insertText(_ string: Any, replacementRange: NSRange) {
            marked = NSAttributedString()
            let text: String? =
                if let str = string as? String {
                    str
                } else if let attr = string as? NSAttributedString {
                    attr.string
                } else {
                    nil
                }
            if let text, !text.isEmpty {
                onInput?(AskTakeoverInput(kind: .text, text: text))
            }
        }

        func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            if let attr = string as? NSAttributedString {
                marked = attr
            } else if let str = string as? String {
                marked = NSAttributedString(string: str)
            }
        }

        func unmarkText() { marked = NSAttributedString() }
        func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
        func markedRange() -> NSRange {
            marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0)
        }
        func hasMarkedText() -> Bool { marked.length > 0 }
        func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
            nil
        }
        func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
        func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
        func characterIndex(for point: NSPoint) -> Int { NSNotFound }

        override func doCommand(by selector: Selector) {
            let mapped: UInt16? =
                switch selector {
                case #selector(insertNewline(_:)): 36
                case #selector(insertTab(_:)): 48
                case #selector(deleteBackward(_:)): 51
                case #selector(deleteForward(_:)): 117
                case #selector(moveUp(_:)): 126
                case #selector(moveDown(_:)): 125
                case #selector(moveLeft(_:)): 123
                case #selector(moveRight(_:)): 124
                default: nil
                }
            if let keyCode = mapped {
                onInput?(AskTakeoverInput(kind: .keyDown, keyCode: keyCode))
            }
        }

        // MARK: - Actions - Geometry

        private func sendPointer(_ kind: AskTakeoverInput.Kind, event: NSEvent, button: Int?) {
            guard let image else { return }
            let local = convert(event.locationInWindow, from: nil)
            let rect = renderedImageRect(for: image)
            guard rect.width > 0, rect.height > 0, rect.contains(local) else { return }
            let u = Double((local.x - rect.minX) / rect.width)
            let v = Double((local.y - rect.minY) / rect.height)
            onInput?(
                AskTakeoverInput(
                    kind: kind,
                    u: u,
                    v: v,
                    button: button,
                    clickCount: max(1, event.clickCount),
                    modifiers: Self.modifiers(from: event.modifierFlags)
                )
            )
        }

        private func renderedImageRect(for image: CGImage) -> CGRect {
            let imageSize = CGSize(width: max(1, image.width), height: max(1, image.height))
            let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let width = imageSize.width * scale
            let height = imageSize.height * scale
            return CGRect(
                x: (bounds.width - width) / 2,
                y: (bounds.height - height) / 2,
                width: width,
                height: height
            )
        }

        private static func modifiers(from flags: NSEvent.ModifierFlags) -> UInt64 {
            var bits: UInt64 = 0
            if flags.contains(.shift) { bits |= 1 << 0 }
            if flags.contains(.control) { bits |= 1 << 1 }
            if flags.contains(.option) { bits |= 1 << 2 }
            if flags.contains(.command) { bits |= 1 << 3 }
            return bits
        }

        private static func isSpecialKeyCode(_ code: UInt16) -> Bool {
            [36, 48, 51, 53, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(code)
        }
    }
#endif

// MARK: - iOS / iPadOS Interactive Canvas

#if os(iOS)
    private struct TakeoverIOSCanvas: UIViewRepresentable {
        let image: CGImage
        @Binding var wantsKeyboard: Bool
        @Binding var zoomScale: CGFloat
        @Binding var lastZoomScale: CGFloat
        let onInput: (AskTakeoverInput) -> Void

        func makeUIView(context: Context) -> TakeoverUIView {
            let view = TakeoverUIView()
            view.onInput = onInput
            view.onKeyboardDismissed = { wantsKeyboard = false }
            view.update(image: image, zoomScale: zoomScale)
            return view
        }

        func updateUIView(_ uiView: TakeoverUIView, context: Context) {
            uiView.onInput = onInput
            uiView.onKeyboardDismissed = { wantsKeyboard = false }
            uiView.update(image: image, zoomScale: zoomScale)
            if wantsKeyboard, !uiView.isFirstResponder {
                uiView.becomeFirstResponder()
            } else if !wantsKeyboard, uiView.isFirstResponder {
                uiView.resignFirstResponder()
            }
        }
    }

    private final class TakeoverUIView: UIView, UIKeyInput, UIGestureRecognizerDelegate {
        // MARK: - Variables

        var onInput: ((AskTakeoverInput) -> Void)?
        var onKeyboardDismissed: (() -> Void)?

        private let imageView = UIImageView()
        private var currentZoom: CGFloat = 1.0
        private var lastPanTranslation: CGPoint = .zero
        private var isDraggingPointer = false

        override var canBecomeFirstResponder: Bool { true }
        var hasText: Bool { true }
        var autocorrectionType: UITextAutocorrectionType = .no
        var autocapitalizationType: UITextAutocapitalizationType = .none

        // MARK: - Initializers

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            addSubview(imageView)

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            doubleTap.numberOfTapsRequired = 2
            singleTap.require(toFail: doubleTap)

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            let oneFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerDrag(_:)))
            oneFingerPan.minimumNumberOfTouches = 1
            oneFingerPan.maximumNumberOfTouches = 1

            let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
            twoFingerPan.minimumNumberOfTouches = 2
            twoFingerPan.maximumNumberOfTouches = 2
            twoFingerPan.delegate = self

            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
            pinch.delegate = self

            addGestureRecognizer(singleTap)
            addGestureRecognizer(doubleTap)
            addGestureRecognizer(longPress)
            addGestureRecognizer(oneFingerPan)
            addGestureRecognizer(twoFingerPan)
            addGestureRecognizer(pinch)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            imageView.bounds = bounds
            imageView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }

        // MARK: - Actions - Rendering

        func update(image: CGImage, zoomScale: CGFloat) {
            imageView.image = UIImage(cgImage: image)
            if abs(zoomScale - currentZoom) > 0.01 {
                currentZoom = max(1.0, min(3.5, zoomScale))
                imageView.transform = CGAffineTransform(scaleX: currentZoom, y: currentZoom)
            }
        }

        // MARK: - Actions - UIKeyInput

        func insertText(_ text: String) {
            if text == "\n" {
                onInput?(AskTakeoverInput(kind: .keyDown, keyCode: 36))
                onInput?(AskTakeoverInput(kind: .keyUp, keyCode: 36))
            } else {
                onInput?(AskTakeoverInput(kind: .text, text: text))
            }
        }

        func deleteBackward() {
            onInput?(AskTakeoverInput(kind: .keyDown, keyCode: 51))
            onInput?(AskTakeoverInput(kind: .keyUp, keyCode: 51))
        }

        override func resignFirstResponder() -> Bool {
            let ok = super.resignFirstResponder()
            if ok { onKeyboardDismissed?() }
            return ok
        }

        // MARK: - Actions - Gestures

        @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
            onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 1))
            onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 1))
        }

        @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
            onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 2))
            onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 2))
        }

        @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                let (u, v) = normalizedPoint(from: gesture.location(in: imageView))
            else { return }
            onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 1, clickCount: 1))
            onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 1, clickCount: 1))
        }

        @objc private func handleOneFingerDrag(_ gesture: UIPanGestureRecognizer) {
            guard let (u, v) = normalizedPoint(from: gesture.location(in: imageView)) else { return }
            switch gesture.state {
            case .began:
                isDraggingPointer = true
                onInput?(AskTakeoverInput(kind: .pointerDown, u: u, v: v, button: 0, clickCount: 1))
            case .changed where isDraggingPointer:
                onInput?(AskTakeoverInput(kind: .pointerMove, u: u, v: v, button: 0))
            case .ended, .cancelled, .failed:
                if isDraggingPointer {
                    isDraggingPointer = false
                    onInput?(AskTakeoverInput(kind: .pointerUp, u: u, v: v, button: 0, clickCount: 1))
                }
            default:
                break
            }
        }

        @objc private func handleTwoFingerScroll(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: self)
            switch gesture.state {
            case .began:
                lastPanTranslation = translation
            case .changed:
                let dx = Double(translation.x - lastPanTranslation.x) * 1.5
                let dy = Double(translation.y - lastPanTranslation.y) * 1.5
                lastPanTranslation = translation
                onInput?(AskTakeoverInput(kind: .scroll, deltaX: dx, deltaY: dy))
            default:
                lastPanTranslation = .zero
            }
        }

        @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .changed {
                let next = max(1.0, min(3.5, currentZoom * gesture.scale))
                gesture.scale = 1.0
                currentZoom = next
                imageView.transform = CGAffineTransform(scaleX: next, y: next)
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        private func normalizedPoint(from pointInImageView: CGPoint) -> (Double, Double)? {
            guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return nil }
            let viewSize = imageView.bounds.size
            let scale = min(viewSize.width / image.size.width, viewSize.height / image.size.height)
            let renderedW = image.size.width * scale
            let renderedH = image.size.height * scale
            let originX = (viewSize.width - renderedW) / 2
            let originY = (viewSize.height - renderedH) / 2
            let rect = CGRect(x: originX, y: originY, width: renderedW, height: renderedH)
            guard rect.width > 0, rect.height > 0, rect.contains(pointInImageView) else { return nil }
            return (
                Double((pointInImageView.x - rect.minX) / rect.width),
                Double((pointInImageView.y - rect.minY) / rect.height)
            )
        }
    }
#endif
