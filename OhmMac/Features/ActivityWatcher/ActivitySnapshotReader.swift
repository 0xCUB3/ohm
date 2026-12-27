import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OhmMemory
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

// MARK: - Types

/// The window an app has in front, as text: no picture of it is kept.
struct ActivityWindow: Sendable, Equatable {
    var id: CGWindowID?
    var title = ""
    var url: String?
}

// MARK: - ActivitySnapshotReader

/// Reads what the app in front shows, off the main thread. The window server names the window, Accessibility gives its
/// title, address and text, and Vision recognizes text only in a window that shares none. Nothing here asks for a
/// permission, and nothing runs unless `OhmMenuBarWatcher` asks for a reading.
enum ActivitySnapshotReader {
    // MARK: - Static Variables

    /// Upper bound on captured screenshot dimension for fast, low-memory on-device text recognition.
    private static let maxOCRSide: CGFloat = 1_600
    /// Less text than this from Accessibility means that the app draws its own, as a game or a canvas does.
    private static let blindTextLength = 40
    /// How long an app may take over one Accessibility answer, so a hung one costs little.
    private static let messagingTimeout: Float = 0.25
    private static let maxElements = 400
    private static let maxChildren = 100
    private static let walkBudget: Duration = .milliseconds(300)
    private static let queue = DispatchQueue(label: "app.ohm.activity-watcher.read", qos: .utility)
    /// Parts of a window that hold controls and not what the person reads.
    private static let skippedRoles: Set<String> = [
        kAXMenuBarRole, kAXMenuRole, kAXToolbarRole, kAXScrollBarRole, kAXButtonRole, kAXPopUpButtonRole,
        kAXImageRole, kAXSliderRole, kAXCheckBoxRole, kAXRadioButtonRole,
    ]
    private static let textEntryRoles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole]

    /// Apps that open both web addresses and web pages, whose address must be known before their text is read.
    @MainActor private static let webBrowserBundleIDs: Set<String> = {
        guard let address = URL(string: "https://example.com") else { return [] }
        let opensAddresses = Set(NSWorkspace.shared.urlsForApplications(toOpen: address))
        return Set(
            NSWorkspace.shared.urlsForApplications(toOpen: UTType.html).filter(opensAddresses.contains)
                .compactMap { Bundle(url: $0)?.bundleIdentifier })
    }()

    // MARK: - Actions - System Probes

    /// True when macOS secure event input is enabled (for example in a password field or Terminal secure input).
    static func isSecureInputActive() -> Bool {
        IsSecureEventInputEnabled()
    }

    /// True only when Screen Recording permission has already been granted. Never triggers a system prompt.
    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// True only when Accessibility permission has already been granted. Never triggers a system prompt.
    static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    @MainActor static func isWebBrowser(_ bundleID: String) -> Bool {
        webBrowserBundleIDs.contains(bundleID)
    }

    // MARK: - Actions - Window

    /// The window `pid` has in front, with its title and address as far as the permissions already given allow.
    static func window(of pid: pid_t) async -> ActivityWindow {
        await reading {
            let focused = hasAccessibilityPermission() ? focusedWindow(of: application(pid)) : nil
            let title = focused.flatMap { string($0, kAXTitleAttribute) } ?? ""
            let listed = listedWindow(of: pid, titled: title)
            let address = focused.flatMap { string($0, kAXDocumentAttribute) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ActivityWindow(
                id: listed.id, title: stableTitle(title.isEmpty ? listed.title : title),
                url: address?.isEmpty == false ? address : nil)
        }
    }

    /// `title` without what changes while the window stays the same: a progress spinner and a count of unread items.
    static func stableTitle(_ title: String) -> String {
        let still = String(
            String.UnicodeScalarView(
                title.unicodeScalars.filter {
                    !(0x2800...0x28FF).contains($0.value) && !(0x2720...0x274B).contains($0.value)
                }))
        return still.replacing(/^\s*\(\d+\+?\)\s*/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func listedWindow(of pid: pid_t, titled wanted: String) -> (id: CGWindowID?, title: String) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = list.compactMap { entry -> (id: CGWindowID?, title: String)? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
            else { return nil }
            let title = (entry[kCGWindowName as String] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return ((entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value, title)
        }
        return windows.first { !wanted.isEmpty && $0.title == wanted } ?? windows.first { !$0.title.isEmpty }
            ?? windows.first ?? (nil, "")
    }

    // MARK: - Actions - Accessibility Text

    /// The text on screen in the window `pid` has in front, as the app itself describes it.
    static func accessibilityText(of pid: pid_t) async -> String {
        await reading {
            guard hasAccessibilityPermission() else { return "" }
            let app = application(pid)
            let deadline = ContinuousClock.now + walkBudget
            var visited = 0
            let text = walk(app, until: deadline, visited: &visited)
            // Electron may expose only the window until a client explicitly requests its accessibility tree.
            guard isBlind(text), visited < maxElements, prepare(app, until: deadline) else { return text }
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            let retry = walk(app, until: deadline, visited: &visited)
            return retry.count > text.count ? retry : text
        }
    }

    /// Keep each message within the time remaining across both walks, including calls on child elements.
    private static func prepare(_ element: AXUIElement, until deadline: ContinuousClock.Instant) -> Bool {
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { return false }
        let seconds = Float(remaining / .seconds(1))
        AXUIElementSetMessagingTimeout(element, min(messagingTimeout, seconds))
        return true
    }

    private static func walk(_ app: AXUIElement, until deadline: ContinuousClock.Instant, visited: inout Int) -> String
    {
        guard visited < maxElements, prepare(app, until: deadline), let window = focusedWindow(of: app),
            prepare(window, until: deadline)
        else { return "" }
        let bounds = frame(attribute(window, "AXFrame"))
        var lines: [String] = []
        var room = ActivityMemoryStore.maxSummaryLength
        var waiting = [window]
        while let element = waiting.popLast(), room > 0, visited < maxElements, prepare(element, until: deadline) {
            visited += 1
            let values = attributes(element, [kAXRoleAttribute, kAXSubroleAttribute, "AXFrame"])
            let role = values[0] as? String ?? ""
            if skippedRoles.contains(role) || values[1] as? String == kAXSecureTextFieldSubrole { continue }
            if let bounds, let place = frame(values[2]), !place.isEmpty, !place.intersects(bounds) { continue }
            let isEntry = textEntryRoles.contains(role)
            guard isEntry || role == kAXStaticTextRole else {
                waiting.append(contentsOf: children(of: element, role: role, until: deadline).reversed())
                continue
            }
            guard prepare(element, until: deadline) else { break }
            let text = (isEntry ? visibleText(of: element, until: deadline) : string(element, kAXValueAttribute) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text != lines.last else { continue }
            lines.append(String(text.prefix(room)))
            room -= text.count + 1
        }
        return lines.joined(separator: "\n")
    }

    /// Whether `text` is too little to be what the window shows.
    static func isBlind(_ text: String) -> Bool {
        text.count < blindTextLength
    }

    private static func visibleText(of element: AXUIElement, until deadline: ContinuousClock.Instant) -> String {
        var range = CFRange(location: 0, length: 0)
        if let visible = attribute(element, kAXVisibleCharacterRangeAttribute),
            CFGetTypeID(visible) == AXValueGetTypeID()
        {
            AXValueGetValue(visible as! AXValue, .cfRange, &range)
        }
        guard prepare(element, until: deadline) else { return "" }
        let count = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? 0
        if range.length <= 0 { range = CFRange(location: 0, length: count) }
        range.length = min(range.length, ActivityMemoryStore.maxSummaryLength)
        var text: CFTypeRef?
        if range.length > 0, prepare(element, until: deadline), let parameter = AXValueCreate(.cfRange, &range),
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text) == .success,
            let text = text as? String
        {
            return text
        }
        // A long document's whole value is never asked for.
        guard count <= ActivityMemoryStore.maxSummaryLength, prepare(element, until: deadline) else { return "" }
        return string(element, kAXValueAttribute) ?? ""
    }

    private static func children(of element: AXUIElement, role: String, until deadline: ContinuousClock.Instant)
        -> [AXUIElement]
    {
        let holdsRows = [kAXTableRole, kAXOutlineRole, kAXListRole].contains(role)
        let names = holdsRows ? [kAXVisibleRowsAttribute, kAXVisibleChildrenAttribute] : []
        for name in names + [kAXChildrenAttribute] {
            guard prepare(element, until: deadline) else { break }
            var values: CFArray?
            if AXUIElementCopyAttributeValues(element, name as CFString, 0, maxChildren, &values) == .success,
                let elements = values as? [AXUIElement], !elements.isEmpty
            {
                return elements
            }
        }
        return []
    }

    // MARK: - Actions - Accessibility Attributes

    static func application(_ pid: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, messagingTimeout)
        return application
    }

    static func focusedWindow(of application: AXUIElement) -> AXUIElement? {
        guard let window = attribute(application, kAXFocusedWindowAttribute),
            CFGetTypeID(window) == AXUIElementGetTypeID()
        else { return nil }
        let element = window as! AXUIElement
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return element
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// Several attributes for one message to the app, each nil when the element has none.
    private static func attributes(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
        var copied: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &copied) == .success,
            let values = copied as? [CFTypeRef], values.count == names.count
        else { return Array(repeating: nil, count: names.count) }
        return values
    }

    private static func frame(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &frame) ? frame : nil
    }

    // MARK: - Actions - Screen Text

    /// Captures a single downscaled frame of `windowID` and runs `.accurate` on-device Vision text recognition inside
    /// an `autoreleasepool` so the temporary `CGImage` is freed immediately. Returns `""` if permission is missing
    /// or the window is unavailable. Never prompts for Screen Recording permission.
    static func recognizeWindowText(windowID: CGWindowID, pid: pid_t) async -> String {
        guard hasScreenRecordingPermission() else { return "" }
        guard let image = await captureDownscaledWindowImage(windowID: windowID, pid: pid) else {
            return ""
        }
        return await recognizeText(in: image)
    }

    private static func captureDownscaledWindowImage(windowID: CGWindowID, pid: pid_t) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard
                let window = content.windows.first(where: {
                    $0.windowID == windowID && $0.owningApplication?.processID == pid
                })
            else {
                return nil
            }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = filter.contentRect.size
            let longestSide = max(size.width, size.height, 1)
            let scale = min(CGFloat(filter.pointPixelScale), maxOCRSide / longestSide)

            let configuration = SCStreamConfiguration()
            configuration.width = max(1, Int(size.width * scale))
            configuration.height = max(1, Int(size.height * scale))
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            return nil
        }
    }

    private static func recognizeText(in image: CGImage) async -> String {
        await reading {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.minimumTextHeight = 0.008
            do {
                try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            } catch {
                return ""
            }
            var lines: [String] = []
            var room = ActivityMemoryStore.maxSummaryLength
            for observation in request.results ?? [] where room > 0 {
                let line = (observation.topCandidates(1).first?.string ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                lines.append(String(line.prefix(room)))
                room -= line.count + 1
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Runs `read` on the reader's own queue, since every call to another app waits for its answer.
    private static func reading<Value: Sendable>(_ read: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in
            queue.async { done.resume(returning: autoreleasepool(invoking: read)) }
        }
    }
}

// MARK: - ActivityWindowFollower

/// Tells when the app in front changes its window or that window's title, so nothing has to ask again and again.
@MainActor
final class ActivityWindowFollower {
    // MARK: - Variables

    let pid: pid_t
    private let application: AXUIElement
    private var window: AXUIElement?
    private var observer: AXObserver?
    private let changed: @MainActor (_ title: String) -> Void

    // MARK: - Initializers

    /// Nil when Accessibility is not allowed or the app takes no observer.
    init?(pid: pid_t, changed: @escaping @MainActor (_ title: String) -> Void) {
        guard ActivitySnapshotReader.hasAccessibilityPermission() else { return nil }
        self.pid = pid
        self.changed = changed
        application = ActivitySnapshotReader.application(pid)
        let heard: AXObserverCallback = { _, _, name, context in
            guard let context else { return }
            let follower = Unmanaged<ActivityWindowFollower>.fromOpaque(context).takeUnretainedValue()
            let isNewWindow = name as String == kAXFocusedWindowChangedNotification
            // The observer's source is on the main run loop.
            MainActor.assumeIsolated { follower.hear(isNewWindow: isNewWindow) }
        }
        guard AXObserverCreate(pid, heard, &observer) == .success, let observer else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        AXObserverAddNotification(observer, application, kAXFocusedWindowChangedNotification as CFString, context)
        followWindow()
    }

    isolated deinit {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: - Actions - Following

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func hear(isNewWindow: Bool) {
        if isNewWindow { followWindow() }
        changed(window.flatMap { ActivitySnapshotReader.string($0, kAXTitleAttribute) } ?? "")
    }

    private func followWindow() {
        guard let observer else { return }
        let title = kAXTitleChangedNotification as CFString
        if let window { AXObserverRemoveNotification(observer, window, title) }
        window = ActivitySnapshotReader.focusedWindow(of: application)
        if let window { AXObserverAddNotification(observer, window, title, context) }
    }
}
