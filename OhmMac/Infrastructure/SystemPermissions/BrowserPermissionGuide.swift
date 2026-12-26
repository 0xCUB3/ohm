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
            settingsPath: String(localized: "System Settings > Privacy & Security > Accessibility"),
            settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"),
            requiresRelaunch: false,
            isAllowed: { AXIsProcessTrusted() })
        static let screenRecording = Permission(
            id: "Privacy_ScreenCapture", service: "ScreenCapture", title: String(localized: "Screen Recording"),
            settingsPath: String(
                localized: "System Settings > Privacy & Security > Screen & System Audio Recording"
            ),
            settingsURL: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
            requiresRelaunch: true,
            isAllowed: { CGPreflightScreenCaptureAccess() })
        static let fullDiskAccess = Permission(
            id: "Privacy_AllFiles", service: "SystemPolicyAllFiles", title: String(localized: "Full Disk Access"),
            settingsPath: String(localized: "System Settings > Privacy & Security > Full Disk Access"),
            settingsURL: BrowserSystemSettingsPage.fullDiskAccess,
            requiresRelaunch: true,
            isAllowed: { false })

        // MARK: - Variables

        /// The list's name in System Settings' addresses.
        let id: String
        /// What macOS calls it when an app's answer is cleared.
        let service: String
        let title: String
        let settingsPath: String
        let settingsURL: URL?
        let requiresRelaunch: Bool
        let isAllowed: @Sendable () -> Bool

        // MARK: - Initializers

        private init(
            id: String, service: String, title: String, settingsPath: String, settingsURL: URL?,
            requiresRelaunch: Bool, isAllowed: @escaping @Sendable () -> Bool
        ) {
            self.id = id
            self.service = service
            self.title = title
            self.settingsPath = settingsPath
            self.settingsURL = settingsURL
            self.requiresRelaunch = requiresRelaunch
            self.isAllowed = isAllowed
        }

        /// The list for what an agent's action takes.
        init(_ permission: ComputerPermission) {
            switch permission {
            case .accessibility: self = .accessibility
            case .screenRecording: self = .screenRecording
            }
        }
    }

    // MARK: - Static Variables

    static let shared = BrowserPermissionGuide()

    private static let settingsBundleID = "com.apple.systempreferences"
    private static let standardSize = NSSize(width: 360, height: 184)
    private static let relaunchSize = NSSize(width: 380, height: 222)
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

    // MARK: - Actions - Showing

    func show(_ permission: Permission) {
        guard !permission.isAllowed(), let url = permission.settingsURL else { return }
        close()
        following = Task { [weak self] in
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

    /// Clears a stale permission entry only when the person explicitly requests it.
    private static func resetAnswer(to permission: Permission) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let service = permission.service
        Task.detached {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, bundleID]
            guard (try? reset.run()) != nil else { return }
            reset.waitUntilExit()
        }
    }

    private static func relaunchApplication() {
        guard !BrowserLaunchEnvironment.current.requiresIsolation else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    BrowserNoticeCenter.shared.post(
                        .failure(String(localized: "Couldn’t relaunch Ohm. \(error.localizedDescription)")))
                    return
                }
                NSApp.terminate(nil)
            }
        }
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
        let size = permission.requiresRelaunch ? Self.relaunchSize : Self.standardSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let canRelaunch = !BrowserLaunchEnvironment.current.requiresIsolation
        let content = NSHostingView(
            rootView: BrowserPermissionGuideView(
                permission: permission,
                canRelaunch: canRelaunch,
                close: { [weak self] in self?.close() },
                relaunch: { [weak self] in
                    self?.close()
                    Self.relaunchApplication()
                },
                resetPermission: { Self.resetAnswer(to: permission) }))
        // The panel keeps its size. The content fills it.
        content.sizingOptions = []
        panel.contentView = content
        self.panel = panel
        return panel
    }

    /// Under the list, or over the window's lower edge when the screen ends there.
    private func place(_ panel: NSPanel, under settings: NSRect) {
        let size = panel.frame.size
        let list = NSRect(
            x: settings.minX + Self.sidebarWidth, y: settings.minY, width: settings.width - Self.sidebarWidth,
            height: settings.height)
        let visible = (NSScreen.screens.first { $0.frame.intersects(settings) } ?? NSScreen.main)?.visibleFrame
        let below = settings.minY - Self.gap - size.height
        let origin = NSPoint(
            x: (list.midX - size.width / 2).rounded(), y: max(below, (visible?.minY ?? below) + Self.gap))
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

    let permission: BrowserPermissionGuide.Permission
    let canRelaunch: Bool
    let close: () -> Void
    let relaunch: () -> Void
    let resetPermission: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmsReset = false

    private var name: String { FileManager.default.displayName(atPath: Bundle.main.bundlePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce.up, options: .repeat(.periodic(delay: 1.2)), isActive: !reduceMotion)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Drag \(name) into the list above to allow \(permission.title).")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: permission.settingsPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            BrowserDraggableApp(name: name)
                .frame(height: 52)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if permission.requiresRelaunch {
                Text("macOS requires Quit & Reopen \(name) after turning on \(permission.title).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if confirmsReset {
                    Button("Confirm Reset") {
                        confirmsReset = false
                        resetPermission()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    Button("Cancel") { confirmsReset = false }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                } else {
                    Button("Reset Permission…") { confirmsReset = true }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                }
                Spacer(minLength: 0)
                if permission.requiresRelaunch && canRelaunch {
                    Button("Relaunch Ohm", action: relaunch)
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                }
            }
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
