import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OhmCore
import OhmMemory
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers
import Vision

// MARK: - Types

/// The window an app has in front, as text: no picture of it is kept.
struct ActivityWindow: Sendable, Equatable {
    var id: CGWindowID?
    var accessibilityTitle = ""
    var listedTitle = ""
    var url: String?
    var focused: ActivityElement?

    var title: String { accessibilityTitle.isEmpty ? listedTitle : accessibilityTitle }

    /// The address of a page, without that of a file or what a form put in it.
    var webAddress: String? {
        url.flatMap { URL(string: $0)?.isFileURL == true ? nil : ActivityPrivateText.redact(address: $0) }
    }
    var filePath: String? {
        url.flatMap(URL.init(string:)).flatMap { $0.isFileURL ? $0.path(percentEncoded: false) : nil }
    }
}

/// Text read from another app, and how much of what is there it covers.
struct ActivityText: Sendable, Equatable {
    static let empty = ActivityText(text: "", coverage: .visible)

    var text: String
    var coverage: ContextCoverage
}

/// A text field in another app and what it holds.
struct ActivityField: Sendable {
    let key: String
    let label: String
    let content: ActivityText
}

/// An element of another app's window, which only the reader's queue asks anything of.
struct ActivityElement: @unchecked Sendable, Equatable {
    let element: AXUIElement
}

// MARK: - ActivityPrivateText

/// Takes the numbers and codes that identify or authorize a person out of text before it is kept. The store itself
/// takes out keys, tokens and passwords that are named as such.
enum ActivityPrivateText {
    // MARK: - Static Variables

    /// What stands where something was taken out.
    static let placeholder = "[REDACTED]"

    private static let cardRun = expression(#"(?<![0-9])[0-9](?:[ -]?[0-9]){12,18}(?![0-9])"#)
    private static let socialSecurity = expression(#"(?<![0-9-])[0-9]{3}-[0-9]{2}-[0-9]{4}(?![0-9-])"#)
    private static let codeAfterName = expression(
        #"(?i)(\b(?:code|otp|passcode|pin|verif(?:y|ication)|auth(?:entication)?|2fa|sign[- ]?in|log[- ]?in)\b"#
            + #"[^0-9]{0,36})(?:[A-Z]-)?[0-9][0-9 -]{2,8}[0-9]\b"#)
    private static let codeBeforeName = expression(
        #"(?i)\b(?:[A-Z]-)?[0-9][0-9 -]{2,8}[0-9]\b([^0-9]{0,48}\b(?:code|otp|passcode|verif(?:y|ication)|"#
            + #"auth(?:entication)?|2fa|sign[- ]?in|log[- ]?in)\b)"#)
    private static let secretName = expression(
        #"(?i)pass.?(?:word|code|phrase|wd)|\bpwd\b|\botp\b|one.?time|(?:verification|security).?code|card.?number|"#
            + #"credit.?card|\bcv[vc]\d?\b|\bpw\b|\bssn\b|social.?security|\bpin\b|secret|api.?key"#)

    // MARK: - Actions - Redacting

    /// `text` without card and Social Security numbers, or any of `knownSecrets`. With `withoutCodes`, it also loses
    /// the digits beside a word for a one-time code.
    nonisolated static func redact(
        _ text: String, knownSecrets: [String] = [], withoutCodes: Bool = false
    ) async -> String {
        var clean = withoutNumbers(text)
        if withoutCodes {
            clean = replacing(codeAfterName, in: clean, with: "$1" + placeholder)
            clean = replacing(codeBeforeName, in: clean, with: placeholder + "$1")
        }
        return knownSecrets.isEmpty ? clean : SecretRedactor.redact(clean, knownSecrets: knownSecrets)
    }

    /// `address` without what a form that was sent as an address put in it: anything named like a secret, and card and
    /// Social Security numbers.
    static func redact(address: String) -> String {
        guard var parts = URLComponents(string: address), let items = parts.percentEncodedQueryItems else {
            return address
        }
        let kept = items.filter { item in
            let value = item.value?.removingPercentEncoding ?? ""
            let name = item.name.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }.replacing("_", with: " ")
            return !isSecretName(name) && withoutNumbers(value) == value
        }
        guard kept.count < items.count else { return address }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.string ?? address
    }

    private static func withoutNumbers(_ text: String) -> String {
        let clean = NSMutableString(string: replacing(socialSecurity, in: text, with: placeholder))
        let runs = cardRun.matches(in: clean as String, range: NSRange(location: 0, length: clean.length))
        for run in runs.reversed() where isCard(clean.substring(with: run.range)) {
            clean.replaceCharacters(in: run.range, with: placeholder)
        }
        return clean as String
    }

    private static func replacing(
        _ expression: NSRegularExpression, in text: String, with template: String
    ) -> String {
        expression.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// Whether a field called `name` holds a secret.
    static func isSecretName(_ name: String) -> Bool {
        secretName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// Whether `text` is nothing but a one-time code, or a password as generators and people make them.
    static func isLoneSecret(_ text: String) -> Bool {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.count <= 10, (4...8).contains(word.filter(\.isNumber).count),
            word.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" })
        {
            return true
        }
        guard (8...64).contains(word.count), !word.contains(where: \.isWhitespace), !word.contains("/"),
            word.wholeMatch(of: /[^@]+@[^@]+\.[A-Za-z]+/) == nil
        else { return false }
        let kinds = [
            word.contains(where: \.isLowercase), word.contains(where: \.isUppercase), word.contains(where: \.isNumber),
            word.contains { !$0.isLetter && !$0.isNumber },
        ]
        return kinds.count { $0 } >= 3 && word.contains(where: \.isNumber)
    }

    private static func expression(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            preconditionFailure("The pattern \(pattern) is a constant that compiles.")
        }
    }

    /// Whether the digits of `run` add up as a card's do.
    private static func isCard(_ run: String) -> Bool {
        let digits = run.compactMap(\.wholeNumberValue)
        let sum = digits.reversed().enumerated().reduce(0) { sum, digit in
            let value = digit.offset.isMultiple(of: 2) ? digit.element : digit.element * 2
            return sum + (value > 9 ? value - 9 : value)
        }
        return sum > 0 && sum.isMultiple(of: 10)
    }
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
    private static let maxElements = 1_200
    private static let maxChildren = 100
    private static let walkBudget: Duration = .milliseconds(500)
    /// The most text kept of one window, and how much of a long document one message asks for.
    private static let maxTextLength = 128 * 1024
    private static let chunkLength = 16 * 1024
    /// How much of the text around a selection is kept on either side.
    private static let selectionMargin = 600
    private static let queue = DispatchQueue(label: "app.ohm.activity-watcher.read", qos: .utility)
    /// Parts of a window that hold controls and not what the person reads.
    private static let skippedRoles: Set<String> = [
        kAXMenuBarRole, kAXMenuRole, kAXToolbarRole, kAXScrollBarRole, kAXPopUpButtonRole,
        kAXImageRole, kAXSliderRole, kAXCheckBoxRole, kAXRadioButtonRole,
    ]
    private static let skippedButtonSubroles: Set<String> = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
        kAXToolbarButtonSubrole,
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
        guard bundleID != ActivityApp.current.bundleID else { return false }
        return ActivityWatcherExclusion.isKnownBrowser(bundleID) || webBrowserBundleIDs.contains(bundleID)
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
                id: listed.id, accessibilityTitle: stableTitle(title), listedTitle: stableTitle(listed.title),
                url: address?.isEmpty == false ? address : nil, focused: focused.map(ActivityElement.init))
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

    /// Read only the window the gate approved, even if focus changes before the queue runs or between walks.
    static func accessibilityText(of pid: pid_t, in window: ActivityWindow) async -> ActivityText {
        await reading {
            guard hasAccessibilityPermission(), let focused = window.focused else { return .empty }
            let app = application(pid)
            let deadline = ContinuousClock.now + walkBudget
            var visited = 0
            let found = walk(focused.element, until: deadline, visited: &visited)
            // Electron may expose only the window until a client explicitly requests its accessibility tree.
            guard isBlind(found.text), visited < maxElements, prepare(app, until: deadline) else { return found }
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            let retry = walk(focused.element, until: deadline, visited: &visited)
            return retry.text.count > found.text.count ? retry : found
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

    private static func walk(
        _ window: AXUIElement, until deadline: ContinuousClock.Instant, visited: inout Int
    ) -> ActivityText {
        guard visited < maxElements, prepare(window, until: deadline) else { return .empty }
        let bounds = frame(attribute(window, "AXFrame"))
        var lines: [String] = []
        var room = maxTextLength
        var documentLength = 0
        var isCutShort = false
        var waiting = [window]
        func appendLine(_ raw: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if let last = lines.last, text == last || last.localizedCaseInsensitiveContains(text) { return }
            if text.count > room { isCutShort = true }
            lines.append(String(text.prefix(room)))
            room -= min(text.count, room) + 1
        }
        let batchAttributes = [
            kAXRoleAttribute, kAXSubroleAttribute, "AXFrame", kAXTitleAttribute, kAXDescriptionAttribute,
            kAXValueAttribute,
        ]
        while let element = waiting.popLast() {
            guard room > 0, visited < maxElements, prepare(element, until: deadline) else {
                isCutShort = true
                break
            }
            visited += 1
            let values = attributes(element, batchAttributes)
            let role = values[0] as? String ?? ""
            let subrole = values[1] as? String
            if skippedRoles.contains(role) || subrole == kAXSecureTextFieldSubrole { continue }
            if role == kAXButtonRole, let subrole, skippedButtonSubroles.contains(subrole) { continue }
            if let bounds, let place = frame(values[2]), !place.isEmpty, !place.intersects(bounds) { continue }
            let isEntry = textEntryRoles.contains(role)
            if isEntry, holdsSecret(element) { continue }
            let label = [values[3], values[4], values[5]]
                .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            if isEntry {
                let found = documentText(of: element, room: room, until: deadline)
                let text = found.text.trimmingCharacters(in: .whitespacesAndNewlines)
                isCutShort = isCutShort || found.coverage != .full || text.count > room
                guard !text.isEmpty, text != lines.last else { continue }
                lines.append(String(text.prefix(room)))
                room -= min(text.count, room) + 1
                documentLength += text.count
                continue
            }
            if role == kAXStaticTextRole {
                let value = (values[5] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                appendLine((value?.isEmpty == false ? value : label) ?? "")
                continue
            }
            if role == "AXHeading" {
                if let label { appendLine(label) }
                waiting.append(contentsOf: children(of: element, role: role, until: deadline).reversed())
                continue
            }
            if role == kAXButtonRole || role == "AXLink" {
                // Capture content buttons and links such as chat author names (e.g. Sunbird/Discord/Slack)
                // while skipping bare 1-character icon glyphs.
                if let label, label.count >= 2 {
                    appendLine(label)
                } else {
                    waiting.append(contentsOf: children(of: element, role: role, until: deadline).reversed())
                }
                continue
            }
            let kids = children(of: element, role: role, until: deadline)
            if kids.isEmpty {
                if role == kAXGroupRole, let label, label.count >= 2 { appendLine(label) }
            } else {
                waiting.append(contentsOf: kids.reversed())
            }
        }
        // A window that is mostly one document was read whole. Any other was read as far as it shows.
        let isDocument = documentLength * 2 > maxTextLength - room
        return ActivityText(
            text: lines.joined(separator: "\n"), coverage: isCutShort ? .partial : isDocument ? .full : .visible)
    }

    /// Whether `text` is too little to be what the window shows.
    static func isBlind(_ text: String) -> Bool {
        text.count < blindTextLength
    }

    /// The text of a field or a document, a chunk at a time, so a long one is never asked for at once. A document with
    /// more text than `room` is read from a little before what it shows.
    private static func documentText(
        of element: AXUIElement, room: Int, until deadline: ContinuousClock.Instant
    ) -> ActivityText {
        guard prepare(element, until: deadline) else { return ActivityText(text: "", coverage: .partial) }
        let count = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue ?? 0
        var start = 0
        if count > room {
            // Whole chunks, so a document that only grew divides into the same blocks as before.
            let shown = range(element, kAXVisibleCharacterRangeAttribute)?.location ?? 0
            start = min(max(0, shown - room / 2), count - room) / chunkLength * chunkLength
        }
        let end = min(count, start + room)
        let text = NSMutableString()
        var place = start
        while place < end, prepare(element, until: deadline),
            let chunk = string(element, in: CFRange(location: place, length: min(chunkLength, end - place)))
        {
            // Appended as UTF-16, because a chunk may end between the halves of one character.
            CFStringAppend(text, chunk)
            place += min(chunkLength, end - place)
        }
        if place > start {
            return ActivityText(text: text as String, coverage: place - start == count ? .full : .partial)
        }
        // Some fields only answer with their whole value, which a long document is never asked for.
        guard count <= chunkLength, prepare(element, until: deadline) else {
            return ActivityText(text: "", coverage: .partial)
        }
        return ActivityText(text: string(element, kAXValueAttribute) ?? "", coverage: .full)
    }

    // MARK: - Actions - Fields

    /// A delayed field notification can belong to a different window than the one just checked.
    private static func belongs(_ element: AXUIElement, to window: ActivityWindow) -> Bool {
        guard let focused = window.focused, let owner = attribute(element, kAXWindowAttribute) else { return false }
        return CFEqual(focused.element, owner)
    }

    /// The field a person paused writing in, or nil when it holds a secret or is no place for a draft.
    static func field(_ field: ActivityElement, in window: ActivityWindow) async -> ActivityField? {
        await reading {
            let element = field.element
            let deadline = ContinuousClock.now + walkBudget
            guard hasAccessibilityPermission(), prepare(element, until: deadline), belongs(element, to: window),
                !holdsSecret(element)
            else { return nil }
            // A single line is a search, a name or an address, and never a draft.
            guard string(element, kAXRoleAttribute) == kAXTextAreaRole else { return nil }
            let content = documentText(of: element, room: maxTextLength, until: deadline)
            guard !content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let label = names(of: element).first ?? ""
            return ActivityField(
                key: string(element, kAXIdentifierAttribute).flatMap { $0.isEmpty ? nil : $0 } ?? label, label: label,
                content: content)
        }
    }

    /// The text selected in `field` and what surrounds it, or nil when nothing is selected or it is a secret.
    static func selection(in field: ActivityElement, window: ActivityWindow) async -> String? {
        await reading {
            let element = field.element
            let deadline = ContinuousClock.now + walkBudget
            guard hasAccessibilityPermission(), prepare(element, until: deadline),
                belongs(element, to: window),
                let selected = string(element, kAXSelectedTextAttribute)?.trimmingCharacters(
                    in: .whitespacesAndNewlines),
                selected.count > 2, !holdsSecret(element)
            else { return nil }
            let quoted = String(selected.prefix(maxTextLength))
            guard let place = range(element, kAXSelectedTextRangeAttribute), prepare(element, until: deadline),
                let count = (attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber)?.intValue
            else { return quoted }
            let start = max(0, place.location - selectionMargin)
            let end = min(count, place.location + place.length + selectionMargin)
            guard end - start <= chunkLength, end - start > place.length, prepare(element, until: deadline),
                let around = string(element, in: CFRange(location: start, length: end - start)) as String?
            else { return quoted }
            return quoted + "\n\n" + around.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func holdsSecret(_ element: AXUIElement) -> Bool {
        string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole
            || attribute(element, "AXContainsProtectedContent") as? Bool == true
            || names(of: element).contains(where: ActivityPrivateText.isSecretName)
    }

    /// What the app calls a field, for the person and for itself.
    private static func names(of element: AXUIElement) -> [String] {
        attributes(
            element,
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute]
        ).compactMap { $0 as? String }.filter { !$0.isEmpty }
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

    private static func string(_ element: AXUIElement, in range: CFRange) -> CFString? {
        var range = range
        var text: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
            AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text) == .success,
            let text, CFGetTypeID(text) == CFStringGetTypeID()
        else { return nil }
        return (text as! CFString)
    }

    private static func range(_ element: AXUIElement, _ name: String) -> CFRange? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    static func focusedElement(of application: AXUIElement) -> AXUIElement? {
        guard let element = attribute(application, kAXFocusedUIElementAttribute),
            CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        return (element as! AXUIElement)
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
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

    /// Captures a single downscaled frame of `snapshot` and runs `.accurate` on-device Vision text recognition inside
    /// an `autoreleasepool` so the temporary `CGImage` is freed immediately. Returns `""` if permission is missing
    /// or the window is unavailable. Never prompts for Screen Recording permission.
    static func recognizeWindowText(in snapshot: ActivityWindow, pid: pid_t) async -> String {
        guard hasScreenRecordingPermission() else { return "" }
        guard let image = await captureDownscaledWindowImage(snapshot, pid: pid) else {
            return ""
        }
        return await recognizeText(in: image)
    }

    private static func captureDownscaledWindowImage(_ snapshot: ActivityWindow, pid: pid_t) async -> CGImage? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 }
            guard let window = windows.first(where: { $0.windowID == snapshot.id }) else { return nil }
            if let bundle = window.owningApplication?.bundleIdentifier, await isWebBrowser(bundle) {
                // CG titles can be identical for a regular and a private window. Never guess which one to OCR.
                guard let focused = snapshot.focused,
                    let bounds = await reading({ frame(attribute(focused.element, "AXFrame")) }),
                    window.frame == bounds, windows.count(where: { $0.frame == bounds }) == 1,
                    !ActivityWatcherExclusion.isExcluded(
                        bundleID: bundle, appName: nil, windowTitle: window.title, isWebBrowser: true)
                else { return nil }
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
            var room = maxTextLength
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

/// Tells when the app in front changes its window or that window's title, and when the person paused writing or
/// selecting in it, so nothing has to ask again and again. It learns that a field changed, and never which key did it.
@MainActor
final class ActivityWindowFollower {
    // MARK: - Types

    enum Change {
        case window(title: String, changedFocus: Bool)
        case paused(writingIn: ActivityElement)
        case selected(in: ActivityElement)
    }

    /// Acts once an element has been still for a while, with one wait for any number of changes.
    @MainActor
    private final class Rest {
        // MARK: - Variables

        private let delay: Duration
        private var element: AXUIElement?
        private var due = ContinuousClock.now
        private var waiting: Task<Void, Never>?

        // MARK: - Initializers

        init(after delay: Duration) { self.delay = delay }

        isolated deinit { waiting?.cancel() }

        // MARK: - Actions - Waiting

        func restart(for element: AXUIElement, then act: @escaping @MainActor (ActivityElement) -> Void) {
            self.element = element
            due = .now + delay
            guard waiting == nil else { return }
            waiting = Task { [weak self] in
                while let due = self?.due, due > .now {
                    try? await Task.sleep(until: due)
                    if Task.isCancelled { return }
                }
                guard let self, let element = self.element else { return }
                (waiting, self.element) = (nil, nil)
                act(ActivityElement(element: element))
            }
        }
    }

    // MARK: - Static Variables

    /// What an app tells of any element in it.
    private static let appNotifications = [
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification, kAXValueChangedNotification,
        kAXSelectedTextChangedNotification,
    ]

    // MARK: - Variables

    let pid: pid_t
    let readsText: Bool
    private(set) var tracksFocus = false
    private let application: AXUIElement
    private var window: AXUIElement?
    private var focused: AXUIElement?
    private var observer: AXObserver?
    private let writing = Rest(after: .seconds(4))
    private let selecting = Rest(after: .milliseconds(750))
    private let changed: @MainActor (Change) -> Void

    // MARK: - Initializers

    /// Nil when Accessibility is not allowed or the app takes no observer. Without `readsText`, only its windows are
    /// followed.
    init?(pid: pid_t, readsText: Bool, changed: @escaping @MainActor (Change) -> Void) {
        guard ActivitySnapshotReader.hasAccessibilityPermission() else { return nil }
        self.pid = pid
        self.readsText = readsText
        self.changed = changed
        application = ActivitySnapshotReader.application(pid)
        let heard: AXObserverCallback = { _, element, name, context in
            guard let context else { return }
            let follower = Unmanaged<ActivityWindowFollower>.fromOpaque(context).takeUnretainedValue()
            let (element, name) = (ActivityElement(element: element), name as String)
            // The observer's source is on the main run loop.
            MainActor.assumeIsolated { follower.hear(name, from: element.element) }
        }
        guard AXObserverCreate(pid, heard, &observer) == .success, let observer else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        for name in readsText ? Self.appNotifications : [kAXFocusedWindowChangedNotification] {
            let result = AXObserverAddNotification(observer, application, name as CFString, context)
            if name == kAXFocusedWindowChangedNotification { tracksFocus = result == .success }
        }
        if readsText { focused = ActivitySnapshotReader.focusedElement(of: application) }
        followWindow()
    }

    isolated deinit {
        guard let observer else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    // MARK: - Actions - Following

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func hear(_ name: String, from element: AXUIElement) {
        switch name {
        case kAXFocusedUIElementChangedNotification: focused = element
        case kAXValueChangedNotification:
            // Progress bars and scrollers change their values too.
            guard let focused, CFEqual(focused, element) else { return }
            writing.restart(for: element) { [changed] in changed(.paused(writingIn: $0)) }
        case kAXSelectedTextChangedNotification:
            selecting.restart(for: element) { [changed] in changed(.selected(in: $0)) }
        default:
            let changedFocus = name == kAXFocusedWindowChangedNotification
            if changedFocus { followWindow() }
            let title = window.flatMap { ActivitySnapshotReader.string($0, kAXTitleAttribute) } ?? ""
            changed(.window(title: title, changedFocus: changedFocus))
        }
    }

    private func followWindow() {
        guard let observer else { return }
        let title = kAXTitleChangedNotification as CFString
        if let window { AXObserverRemoveNotification(observer, window, title) }
        window = ActivitySnapshotReader.focusedWindow(of: application)
        if let window { AXObserverAddNotification(observer, window, title, context) }
    }
}
