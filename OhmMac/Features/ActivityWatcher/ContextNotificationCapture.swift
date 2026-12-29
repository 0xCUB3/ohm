import AppKit
import ApplicationServices
import OhmMemory

/// Keeps the notifications macOS shows, once a person opts in, for Context Awareness.
///
/// It listens to the app that draws them through Accessibility, which it never asks for, and reads a banner only when
/// one appears. A notification whose app it cannot name is left out, because it could come from an excluded one.
@MainActor
final class ContextNotificationCapture {
    // MARK: - Types

    struct Notice: Sendable, Hashable {
        let appName: String
        let title: String
        let body: String
    }

    // MARK: - Static Variables

    private static let bundleID = "com.apple.notificationcenterui"
    /// The banner slides in before it has its text.
    private static let settleDelay: Duration = .milliseconds(400)
    private nonisolated static let messagingTimeout: Float = 0.25
    private nonisolated static let maxElements = 300
    /// How many notices are remembered, to keep each once however often its banner is laid out again.
    private static let rememberedCount = 64
    private nonisolated static let bannerSubroles: Set<String> = [
        "AXNotificationCenterBanner", "AXNotificationCenterAlert",
    ]
    private nonisolated static let queue = DispatchQueue(label: "app.ohm.activity-watcher.notifications", qos: .utility)

    // MARK: - Variables

    private let record: @MainActor (Notice) -> Void
    private var observer: AXObserver?
    private var pid: pid_t?
    private var reading: Task<Void, Never>?
    private var kept: [Notice] = []

    // MARK: - Initializers

    init(record: @escaping @MainActor (Notice) -> Void) { self.record = record }

    isolated deinit { detach() }

    // MARK: - Actions - Watching

    /// Follows Notification Center while `isActive`, and again after macOS restarted it.
    func setActive(_ isActive: Bool) {
        let running =
            isActive && ActivitySnapshotReader.hasAccessibilityPermission()
            ? NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first?.processIdentifier
            : nil
        guard running != pid else { return }
        detach()
        if let running { attach(to: running) } else { kept = [] }
    }

    private func attach(to pid: pid_t) {
        let heard: AXObserverCallback = { _, _, _, context in
            guard let context else { return }
            let capture = Unmanaged<ContextNotificationCapture>.fromOpaque(context).takeUnretainedValue()
            // The observer's source is on the main run loop.
            MainActor.assumeIsolated { capture.bannersDidChange() }
        }
        guard AXObserverCreate(pid, heard, &observer) == .success, let observer else { return }
        self.pid = pid
        let application = ActivitySnapshotReader.application(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        for name in [kAXWindowCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(observer, application, name as CFString, context)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func detach() {
        reading?.cancel()
        reading = nil
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        (observer, pid) = (nil, nil)
    }

    private func bannersDidChange() {
        guard reading == nil, let pid else { return }
        reading = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            let shown = await Self.notices(of: pid)
            guard !Task.isCancelled, let self else { return }
            reading = nil
            for notice in shown where !kept.contains(notice) {
                kept = kept.suffix(Self.rememberedCount - 1) + [notice]
                record(notice)
            }
        }
    }

    // MARK: - Actions - Reading

    private nonisolated static func notices(of pid: pid_t) async -> [Notice] {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: autoreleasepool { banners(of: pid).compactMap(notice) }) }
        }
    }

    /// The banners on screen. Widgets on the desktop are windows of the same app, and none of them is a banner.
    private nonisolated static func banners(of pid: pid_t) -> [AXUIElement] {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)
        var waiting = elements(application, kAXWindowsAttribute)
        var found: [AXUIElement] = []
        var visited = 0
        while let element = waiting.popLast(), visited < maxElements {
            visited += 1
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            if let subrole = ActivitySnapshotReader.string(element, kAXSubroleAttribute),
                bannerSubroles.contains(subrole)
            {
                found.append(element)
            } else {
                waiting += elements(element, kAXChildrenAttribute)
            }
        }
        return found
    }

    /// A banner names its texts, and describes itself as its app followed by them.
    private nonisolated static func notice(in banner: AXUIElement) -> Notice? {
        var texts: [String: String] = [:]
        var waiting = elements(banner, kAXChildrenAttribute)
        var visited = 0
        while let element = waiting.popLast(), visited < maxElements {
            visited += 1
            if ActivitySnapshotReader.string(element, kAXRoleAttribute) == kAXStaticTextRole,
                let name = ActivitySnapshotReader.string(element, kAXIdentifierAttribute),
                let text = ActivitySnapshotReader.string(element, kAXValueAttribute)
            {
                texts[name] = text
            }
            waiting += elements(element, kAXChildrenAttribute)
        }
        guard let title = texts["title"], !title.isEmpty,
            let description = ActivitySnapshotReader.string(banner, kAXDescriptionAttribute),
            let end = description.range(of: ", " + title)?.lowerBound
        else { return nil }
        let appName = description[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else { return nil }
        let body = [texts["subtitle"], texts["body"]].compactMap(\.self).filter { !$0.isEmpty }
        return Notice(appName: appName, title: title, body: body.joined(separator: "\n"))
    }

    private nonisolated static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        ActivitySnapshotReader.attribute(element, name) as? [AXUIElement] ?? []
    }
}
