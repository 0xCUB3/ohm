import AppKit
import SwiftUI

/// Walks the person through a permission macOS grants only from a list in
/// System Settings: it opens that list and floats what to do there next to
/// the window, clear of the list's controls. The guide goes once Ohm is
/// allowed, or when the person closes it or System Settings.
@MainActor
final class BrowserPermissionGuide {
    // MARK: - Static Variables

    static let shared = BrowserPermissionGuide()

    private static let settingsBundleID = "com.apple.systempreferences"
    private static let lastAskingBuildKey = "ohm.permissions.lastAskingBuild"
    private static let standardSize = NSSize(width: 400, height: 224)
    private static let relaunchSize = NSSize(width: 408, height: 256)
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
    private var shownPermission: BrowserSystemPermission?

    // MARK: - Actions - Showing

    func show(_ permission: BrowserSystemPermission) {
        guard !Self.isAllowed(permission), let url = permission.settingsURL else { return }
        if shownPermission == permission, following != nil {
            if let settingsApp = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsBundleID)
                .first
            {
                settingsApp.activate()
            }
            return
        }
        close()
        shownPermission = permission
        NSApp.unhide(nil)
        NSApp.activate()
        following = Task { [weak self] in
            // Its switch can be on and still hold for another copy of Ohm. Without the old answer, one more is enough.
            // Once for each build, so that asking again never takes back what the person allowed meanwhile.
            if permission == .accessibility, Self.isFirstRequestOfBuild() {
                await Self.forgetAnswer(to: permission)
            }
            guard !Task.isCancelled else { return }
            BrowserSystemPermissionMonitor.shared.source.requestSystemPrompt(permission)
            // Give macOS a moment to register the prompt for Accessibility before System Settings comes forward.
            if permission == .accessibility {
                try? await Task.sleep(for: .milliseconds(250))
            }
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
    func grant(_ permission: BrowserSystemPermission) async -> Bool {
        guard !Self.isAllowed(permission) else { return true }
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
        return Self.isAllowed(permission)
    }

    func close() {
        shownPermission = nil
        closed?.resume()
        closed = nil
        following?.cancel()
        following = nil
        panel?.close()
        panel = nil
    }

    /// Builds the guide view directly for previews and screenshots without opening System Settings.
    func makeGuideView(
        for permission: BrowserSystemPermission,
        canRelaunch: Bool = true,
        close: @escaping () -> Void = {},
        relaunch: @escaping () -> Void = {},
        resetPermission: @escaping () -> Void = {}
    ) -> some View {
        BrowserPermissionGuideView(
            permission: permission,
            canRelaunch: canRelaunch,
            close: close,
            relaunch: relaunch,
            resetPermission: resetPermission)
    }

    private static func isAllowed(_ permission: BrowserSystemPermission) -> Bool {
        BrowserSystemPermissionMonitor.shared.isAllowed(permission)
    }

    /// Whether this build asks for the first time, which it does only once.
    private static func isFirstRequestOfBuild() -> Bool {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        defer { UserDefaults.standard.set(build, forKey: lastAskingBuildKey) }
        return UserDefaults.standard.string(forKey: lastAskingBuildKey) != build
    }

    private static func forgetAnswer(to permission: BrowserSystemPermission) async {
        guard let service = permission.tccService, let bundleID = Bundle.main.bundleIdentifier else { return }
        await Task.detached {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", service, bundleID]
            guard (try? reset.run()) != nil else { return }
            reset.waitUntilExit()
        }.value
    }

    /// Starts over with `permission` when the person asks to.
    private static func resetAnswer(to permission: BrowserSystemPermission) {
        Task {
            await forgetAnswer(to: permission)
            await BrowserSystemPermissionMonitor.shared.refresh()
            BrowserSystemPermissionMonitor.shared.source.requestSystemPrompt(permission)
            if let url = permission.settingsURL { NSWorkspace.shared.open(url) }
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
    private func follow(_ permission: BrowserSystemPermission) async {
        let asked = Date.now
        while !Task.isCancelled {
            if Self.isAllowed(permission) {
                await BrowserSystemPermissionMonitor.shared.refresh()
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

    private func makePanel(for permission: BrowserSystemPermission) -> NSPanel {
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

    let permission: BrowserSystemPermission
    let canRelaunch: Bool
    let close: () -> Void
    let relaunch: () -> Void
    let resetPermission: () -> Void
    @State private var confirmsReset = false

    private var name: String { FileManager.default.displayName(atPath: Bundle.main.bundlePath) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: permission.symbol)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: permission.guideInstruction(appName: name))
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
            HStack(spacing: 8) {
                if permission.tccService != nil, permission != .accessibility {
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
                        Button("Reset Stale Entry…") { confirmsReset = true }
                            .controlSize(.small)
                            .buttonStyle(.borderless)
                    }
                }
                Spacer(minLength: 0)
                if permission.requiresRelaunch && canRelaunch {
                    Button("Quit & Reopen Ohm", action: relaunch)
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
