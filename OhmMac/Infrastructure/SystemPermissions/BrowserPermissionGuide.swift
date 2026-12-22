import AppKit
import OhmAgentRuntime
import SwiftUI

/// Walks the person through a permission macOS grants only from a list in
/// System Settings: it opens that list and floats Ohm's icon below it, ready
/// to drag in. The guide goes once Ohm is allowed, or when the person closes
/// it or System Settings.
@MainActor
final class BrowserPermissionGuide {
    // MARK: - Types

    /// A list in System Settings that takes an app dropped on it.
    struct Permission: Identifiable, Sendable {
        // MARK: - Static Variables

        static let accessibility = Permission(
            id: "Privacy_Accessibility", service: "Accessibility", title: String(localized: "Accessibility"),
            isAllowed: { AXIsProcessTrusted() })
        static let screenRecording = Permission(
            id: "Privacy_ScreenCapture", service: "ScreenCapture", title: String(localized: "Screen Recording"),
            isAllowed: { CGPreflightScreenCaptureAccess() })

        // MARK: - Variables

        /// The list's name in System Settings' addresses.
        let id: String
        /// What macOS calls it when an app's answer is cleared.
        let service: String
        let title: String
        let isAllowed: @Sendable () -> Bool

        // MARK: - Initializers

        private init(id: String, service: String, title: String, isAllowed: @escaping @Sendable () -> Bool) {
            self.id = id
            self.service = service
            self.title = title
            self.isAllowed = isAllowed
        }

        /// The list for what an agent's action takes.
        init(_ permission: ComputerPermission) {
            switch permission {
            case .accessibility: self = .accessibility
            case .screenRecording: self = .screenRecording
            }
        }

        var settingsURL: URL? {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(id)")
        }
    }

    // MARK: - Static Variables

    static let shared = BrowserPermissionGuide()

    private static let settingsBundleID = "com.apple.systempreferences"
    private static let size = NSSize(width: 340, height: 132)
    private static let gap: CGFloat = 10
    /// The list sits beside this much sidebar.
    private static let sidebarWidth: CGFloat = 215
    private static let interval: Duration = .milliseconds(120)
    /// How long System Settings gets to show its window.
    private static let patience: TimeInterval = 8

    // MARK: - Variables

    private var panel: NSPanel?
    private var following: Task<Void, Never>?
    private var closed: CheckedContinuation<Void, Never>?
    /// The permissions whose old answer went in this launch.
    private var cleared: Set<String> = []

    // MARK: - Actions - Showing

    func show(_ permission: Permission) {
        guard !permission.isAllowed(), let url = permission.settingsURL else { return }
        close()
        // Once a launch: a later answer is the person's own, which macOS may keep from Ohm until it opens again.
        let isFirst = cleared.insert(permission.id).inserted
        following = Task { [weak self] in
            if isFirst { await Self.clearStaleAnswer(to: permission) }
            guard !Task.isCancelled else { return }
            NSWorkspace.shared.open(url)
            await self?.follow(permission)
        }
    }

    /// Shows the guide and answers once it closes: whether the person allowed `permission`.
    func grant(_ permission: Permission) async -> Bool {
        guard !permission.isAllowed() else { return true }
        await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                show(permission)
                if Task.isCancelled { close() }
                guard following != nil else { return done.resume() }
                closed = done
            }
        } onCancel: {
            Task { @MainActor in close() }
        }
        return permission.isAllowed()
    }

    func close() {
        closed?.resume()
        closed = nil
        following?.cancel()
        following = nil
        panel?.close()
        panel = nil
    }

    /// An answer given to a copy of Ohm signed another way still shows as on
    /// in the list while macOS ignores it, so it goes before Ohm is added again.
    private static func clearStaleAnswer(to permission: Permission) async {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let service = permission.service
        await Task.detached {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, bundleID]
            guard (try? reset.run()) != nil else { return }
            reset.waitUntilExit()
        }.value
    }

    /// Keeps the guide under the settings window until it has done its work.
    private func follow(_ permission: Permission) async {
        let asked = Date.now
        while !Task.isCancelled {
            if permission.isAllowed() {
                close()
                NSApp.activate()
                return
            }
            if let frame = Self.settingsFrame() {
                place(panel ?? makePanel(for: permission), under: frame)
            } else if panel != nil || Date.now.timeIntervalSince(asked) > Self.patience {
                return close()
            }
            try? await Task.sleep(for: Self.interval)
        }
    }

    // MARK: - Actions - Panel

    private func makePanel(for permission: Permission) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let content = NSHostingView(
            rootView: BrowserPermissionGuideView(title: permission.title) { [weak self] in self?.close() })
        // The panel keeps its size. The content fills it.
        content.sizingOptions = []
        panel.contentView = content
        self.panel = panel
        return panel
    }

    /// Under the list, or over the window's lower edge when the screen ends there.
    private func place(_ panel: NSPanel, under settings: NSRect) {
        let list = NSRect(
            x: settings.minX + Self.sidebarWidth, y: settings.minY, width: settings.width - Self.sidebarWidth,
            height: settings.height)
        let visible = (NSScreen.screens.first { $0.frame.intersects(settings) } ?? NSScreen.main)?.visibleFrame
        let below = settings.minY - Self.gap - Self.size.height
        let origin = NSPoint(
            x: (list.midX - Self.size.width / 2).rounded(), y: max(below, (visible?.minY ?? below) + Self.gap))
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Where System Settings' window is, in AppKit's coordinates.
    private static func settingsFrame() -> NSRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: settingsBundleID).first,
            let primary = NSScreen.screens.first,
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[CFString: Any]]
        else { return nil }
        for window in windows where window[kCGWindowOwnerPID] as? pid_t == app.processIdentifier {
            guard window[kCGWindowLayer] as? Int == 0, let bounds = window[kCGWindowBounds] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), frame.width > 400, frame.height > 300
            else { continue }
            return NSRect(
                x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
        return nil
    }
}

private struct BrowserPermissionGuideView: View {
    // MARK: - Variables

    let title: String
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var name: String { FileManager.default.displayName(atPath: Bundle.main.bundlePath) }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce.up, options: .repeat(.periodic(delay: 1.2)), isActive: !reduceMotion)
                Text("Drag \(name) into the list above to allow \(title).")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            BrowserDraggableApp(name: name)
                .frame(height: 52)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .orbitGlassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Ohm's icon and name, which drag as the app itself.
private struct BrowserDraggableApp: NSViewRepresentable {
    // MARK: - Types

    final class Source: NSView, NSDraggingSource {
        private let icon = NSImageView(image: NSApp.applicationIconImage)
        private let label = NSTextField(labelWithString: "")

        init(name: String) {
            super.init(frame: .zero)
            label.stringValue = name
            label.font = .systemFont(ofSize: 13, weight: .medium)
            let row = NSStackView(views: [icon, label])
            row.spacing = 10
            row.translatesAutoresizingMaskIntoConstraints = false
            addSubview(row)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 36), icon.heightAnchor.constraint(equalToConstant: 36),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityLabel(String(localized: "Drag \(name) to System Settings"))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(convert(icon.bounds, from: icon), contents: icon.image)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(
            _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation { [.copy, .link, .generic] }
    }

    // MARK: - Variables

    let name: String

    // MARK: - Actions - View

    func makeNSView(context: Context) -> Source { Source(name: name) }
    func updateNSView(_ source: Source, context: Context) {}
}
