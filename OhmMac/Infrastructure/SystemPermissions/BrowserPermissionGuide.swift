import AppKit
import OhmAgentRuntime
import SwiftUI

/// Walks the person through a permission macOS grants only from a list in
/// System Settings: it opens that list and floats what to do there next to
/// the window, clear of the list's controls. The guide goes once Ohm is
/// allowed, or when the person closes it or System Settings.
@MainActor
final class BrowserPermissionGuide {
    // MARK: - Types

    /// A list of apps in System Settings that a person adds Ohm to.
    struct Permission: Identifiable, Sendable {
        // MARK: - Static Variables

        private static var accessibilitySettingsPath: String {
            if #available(macOS 27, *) {
                return String(localized: "System Settings > Privacy & Security > Device Control and Data Access")
            }
            return String(localized: "System Settings > Privacy & Security > Accessibility")
        }

        static let accessibility = Permission(
            id: "Privacy_Accessibility", service: "Accessibility", title: String(localized: "Accessibility"),
            settingsPath: accessibilitySettingsPath,
            settingsURL: BrowserSystemSettingsPage.accessibility,
            requiresRelaunch: false,
            isAllowed: { AXIsProcessTrusted() },
            requestSystemPrompt: {
                // The name of `kAXTrustedCheckOptionPrompt`, which Swift 6 can't read from here.
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            })
        static let screenRecording = Permission(
            id: "Privacy_ScreenCapture", service: "ScreenCapture", title: String(localized: "Screen Recording"),
            settingsPath: String(
                localized: "System Settings > Privacy & Security > Screen & System Audio Recording"
            ),
            settingsURL: BrowserSystemSettingsPage.screenRecording,
            requiresRelaunch: true,
            isAllowed: { CGPreflightScreenCaptureAccess() },
            requestSystemPrompt: { _ = CGRequestScreenCaptureAccess() })
        static let fullDiskAccess = Permission(
            id: "Privacy_AllFiles", service: "SystemPolicyAllFiles", title: String(localized: "Full Disk Access"),
            settingsPath: String(localized: "System Settings > Privacy & Security > Full Disk Access"),
            settingsURL: BrowserSystemSettingsPage.fullDiskAccess,
            requiresRelaunch: true,
            isAllowed: { false },
            requestSystemPrompt: nil)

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
        /// Asks macOS to register Ohm in the list and present its native permission prompt when applicable.
        let requestSystemPrompt: (@Sendable () -> Void)?

        // MARK: - Initializers

        private init(
            id: String, service: String, title: String, settingsPath: String, settingsURL: URL?,
            requiresRelaunch: Bool, isAllowed: @escaping @Sendable () -> Bool,
            requestSystemPrompt: (@Sendable () -> Void)?
        ) {
            self.id = id
            self.service = service
            self.title = title
            self.settingsPath = settingsPath
            self.settingsURL = settingsURL
            self.requiresRelaunch = requiresRelaunch
            self.isAllowed = isAllowed
            self.requestSystemPrompt = requestSystemPrompt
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
    private static let standardSize = NSSize(width: 392, height: 214)
    private static let relaunchSize = NSSize(width: 400, height: 248)
    private static let gap: CGFloat = 10
    /// The list sits beside this much sidebar.
    private static let sidebarWidth: CGFloat = 215
    private static let interval: Duration = .milliseconds(120)
    /// How long System Settings gets to show its window.
    private static let patience: TimeInterval = 15

    // MARK: - Variables

    private var panel: NSPanel?
    private var following: Task<Void, Never>?
    private var closed: CheckedContinuation<Void, Never>?

    // MARK: - Actions - Showing

    func show(_ permission: Permission) {
        guard !permission.isAllowed(), let url = permission.settingsURL else { return }
        close()
        permission.requestSystemPrompt?()
        following = Task { [weak self] in
            guard !Task.isCancelled else { return }
            NSWorkspace.shared.open(url)
            if let settingsApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsBundleID)
                .first
            {
                settingsApp.activate()
            }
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

    /// Keeps the guide next to the settings window until it has done its work.
    private func follow(_ permission: Permission) async {
        let asked = Date.now
        while !Task.isCancelled {
            if permission.isAllowed() {
                close()
                NSApp.activate()
                return
            }
            if let frame = Self.settingsFrame() {
                place(panel ?? makePanel(for: permission), nextTo: frame)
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

    /// Under the list, or beside the window when the screen ends there. With
    /// room for neither, over the window's lower corner away from the list's
    /// add and remove buttons.
    private func place(_ panel: NSPanel, nextTo settings: NSRect) {
        guard
            let screen = (NSScreen.screens.first { $0.frame.intersects(settings) } ?? NSScreen.main)?.visibleFrame
        else { return }
        let size = panel.frame.size
        let free = screen.insetBy(dx: Self.gap, dy: Self.gap)
        let below = settings.minY - Self.gap - size.height
        let right = settings.maxX + Self.gap
        let left = settings.minX - Self.gap - size.width
        let beside = max(settings.minY, free.minY)
        let origin =
            if below >= free.minY {
                NSPoint(x: ((settings.minX + Self.sidebarWidth + settings.maxX - size.width) / 2).rounded(), y: below)
            } else if right + size.width <= free.maxX {
                NSPoint(x: right, y: beside)
            } else if left >= free.minX {
                NSPoint(x: left, y: beside)
            } else {
                NSPoint(x: min(settings.maxX, free.maxX) - size.width, y: free.minY)
            }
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
    @State private var confirmsReset = false

    private var name: String { FileManager.default.displayName(atPath: Bundle.main.bundlePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turn on \(name) in \(permission.title), or click + and choose \(name) from Applications.")
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: permission.settingsPath)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(
                        "If \(name) is already turned on from an earlier build, click Reset Permission below and turn it on again."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            HStack(spacing: 8) {
                BrowserDraggableApp(name: name)
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
            .padding(.trailing, 10)
            .frame(height: 44)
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

/// Ohm's icon and name, which drag as the app itself for a list that takes a drop.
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
                icon.widthAnchor.constraint(equalToConstant: 28), icon.heightAnchor.constraint(equalToConstant: 28),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityLabel(name)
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
