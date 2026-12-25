import CoreGraphics
import Foundation
import ObjectiveC

// MARK: - Types

/// One ref-indexed UI element extracted from a simulated or physical device hierarchy.
public struct OhmDeviceElementRef: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let ref: String
    public let role: String
    public let label: String?
    public let value: String?
    public let resourceID: String?
    public let bounds: CGRect
    public let depth: Int
    public let isInteractive: Bool
    public let isEnabled: Bool
    public let isFocused: Bool
    public let isSelected: Bool

    /// Center point in device logical coordinates for ref-based tap/long-press actions.
    public var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    // MARK: - Initializers

    public init(
        ref: String, role: String, label: String? = nil, value: String? = nil, resourceID: String? = nil,
        bounds: CGRect, depth: Int = 0, isInteractive: Bool = true, isEnabled: Bool = true,
        isFocused: Bool = false, isSelected: Bool = false
    ) {
        self.ref = ref
        self.role = role
        self.label = label
        self.value = value
        self.resourceID = resourceID
        self.bounds = bounds
        self.depth = depth
        self.isInteractive = isInteractive
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSelected = isSelected
    }
}

/// Compact ref-indexed accessibility snapshot returned by `OhmDeviceAXBridge` and `OhmDeviceController`.
public struct OhmDeviceSnapshot: Codable, Sendable, Equatable {
    // MARK: - Variables

    public let deviceID: String
    public let platform: OhmSimulatedPlatform
    public let elements: [OhmDeviceElementRef]
    public let text: String
    public let isDiff: Bool
    public let unchangedCount: Int
    public let truncated: Bool
    public let fallbackReason: String?
    public let capturedAt: Date

    // MARK: - Initializers

    public init(
        deviceID: String, platform: OhmSimulatedPlatform, elements: [OhmDeviceElementRef], text: String,
        isDiff: Bool = false, unchangedCount: Int = 0, truncated: Bool = false, fallbackReason: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.deviceID = deviceID
        self.platform = platform
        self.elements = elements
        self.text = text
        self.isDiff = isDiff
        self.unchangedCount = unchangedCount
        self.truncated = truncated
        self.fallbackReason = fallbackReason
        self.capturedAt = capturedAt
    }

    // MARK: - Actions - Lookup

    /// Resolves a ref such as `"e3"` to its element entry.
    public func element(ref: String) -> OhmDeviceElementRef? {
        let normalized = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        return elements.first { $0.ref == normalized }
    }
}

private struct RawAXNode {
    let role: String
    let label: String?
    let value: String?
    let resourceID: String?
    let bounds: CGRect
    let depth: Int
    let isInteractive: Bool
    let isEnabled: Bool
    let isFocused: Bool
    let isSelected: Bool
}

private final class UIAutomatorXMLParser: NSObject, XMLParserDelegate {
    // MARK: - Static Variables

    private static let boundsPattern = try? NSRegularExpression(pattern: #"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"#)

    // MARK: - Variables

    private(set) var nodes: [RawAXNode] = []
    private(set) var truncated = false
    private var currentDepth = 0
    private let maxDepth: Int
    private let maxNodes: Int

    // MARK: - Initializers

    init(maxDepth: Int, maxNodes: Int) {
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
    }

    // MARK: - Actions - Parsing

    static func parseBounds(_ raw: String) -> CGRect? {
        guard let match = boundsPattern?.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
            let r1 = Range(match.range(at: 1), in: raw), let r2 = Range(match.range(at: 2), in: raw),
            let r3 = Range(match.range(at: 3), in: raw), let r4 = Range(match.range(at: 4), in: raw),
            let x1 = Double(raw[r1]), let y1 = Double(raw[r2]), let x2 = Double(raw[r3]), let y2 = Double(raw[r4])
        else { return nil }
        return CGRect(x: x1, y: y1, width: max(0, x2 - x1), height: max(0, y2 - y1))
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
        attributes attrs: [String: String] = [:]
    ) {
        guard elementName == "node" else { return }
        defer { currentDepth += 1 }
        guard currentDepth <= maxDepth, nodes.count < maxNodes else {
            truncated = true
            return
        }
        let role = Self.compactRole(from: attrs["class"] ?? "")
        let text = Self.clean(attrs["text"])
        let desc = Self.clean(attrs["content-desc"])
        let label = text ?? desc
        let value = attrs["checked"] == "true" ? "checked" : (text != nil && desc != nil && desc != text ? desc : nil)
        let isInteractive =
            attrs["clickable"] == "true" || attrs["checkable"] == "true" || attrs["scrollable"] == "true"
            || OhmDeviceAXBridge.interactiveRoles.contains(role) || (attrs["focusable"] == "true" && role == "input")
        guard label != nil || isInteractive || role == "image" else { return }
        nodes.append(
            RawAXNode(
                role: role, label: label, value: value, resourceID: Self.clean(attrs["resource-id"]),
                bounds: attrs["bounds"].flatMap(Self.parseBounds) ?? .zero, depth: currentDepth,
                isInteractive: isInteractive, isEnabled: attrs["enabled"] != "false",
                isFocused: attrs["focused"] == "true", isSelected: attrs["selected"] == "true"))
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        if elementName == "node" { currentDepth = max(0, currentDepth - 1) }
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func compactRole(from className: String) -> String {
        let short = (className.split(separator: ".").last.map(String.init) ?? className).lowercased()
        let mappings: [(String, String)] = [
            ("edittext", "input"), ("textfield", "input"), ("button", "button"), ("switch", "switch"),
            ("toggle", "switch"), ("checkbox", "checkbox"), ("radiobutton", "radio"), ("textview", "text"),
            ("imageview", "image"), ("image", "image"), ("scrollview", "scroll"), ("recyclerview", "list"),
            ("listview", "list"), ("webview", "web"),
        ]
        if let hit = mappings.first(where: { short.contains($0.0) }) { return hit.1 }
        return short.isEmpty ? "view" : short
    }
}

/// Zero-daemon accessibility bridge producing compact ref-indexed trees and incremental diffs
/// for Android (`uiautomator`) and Apple Simulators (`CoreSimulator` dynamic ObjC bridge).
public struct OhmDeviceAXBridge: Sendable {
    // MARK: - Static Variables

    public static let depthCacheLimit = 32
    public static let defaultMaxDepth = 24
    public static let minDepthCap = 6
    public static let defaultMaxNodes = 300
    static let interactiveRoles: Set<String> = [
        "button", "input", "switch", "checkbox", "radio", "link", "tab", "slider", "scroll", "list",
    ]
    private static let coreSimulatorPath = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
    private static let coreSimulatorLoaded: Bool = dlopen(coreSimulatorPath, RTLD_LAZY) != nil

    // MARK: - Variables

    private var depthCache: [String: Int] = [:]
    private var depthCacheOrder: [String] = []
    private var previousSnapshots: [String: OhmDeviceSnapshot] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Android UIAutomator

    /// Parses raw `adb exec-out uiautomator dump /dev/tty` output into a compact ref-indexed snapshot.
    public mutating func parseAndroidHierarchy(
        _ rawOutput: String, deviceID: String, interactiveOnly: Bool = false, diffFromPrevious: Bool = true,
        maxDepth: Int? = nil, maxNodes: Int = OhmDeviceAXBridge.defaultMaxNodes, capturedAt: Date = Date()
    ) -> OhmDeviceSnapshot {
        let cap = effectiveDepthCap(for: deviceID, requested: maxDepth)
        let xml = Self.extractXMLPayload(from: rawOutput)
        let delegate = UIAutomatorXMLParser(maxDepth: cap, maxNodes: maxNodes)
        if let data = xml.data(using: .utf8) {
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            _ = parser.parse()
        }
        recordDepth(for: deviceID, requestedCap: cap, truncated: delegate.truncated)
        let filtered = interactiveOnly ? delegate.nodes.filter(\.isInteractive) : delegate.nodes
        return commitSnapshot(
            deviceID: deviceID, platform: .android, elements: Self.assignRefs(filtered), truncated: delegate.truncated,
            fallbackReason: xml.isEmpty ? "No XML hierarchy returned by uiautomator" : nil,
            diffFromPrevious: diffFromPrevious, capturedAt: capturedAt)
    }

    // MARK: - Actions - Apple Simulator Dynamic Bridge

    /// Queries an Apple Simulator via `CoreSimulator`'s dynamic ObjC runtime, falling back cleanly to metadata.
    public mutating func captureAppleSimulatorHierarchy(
        device: OhmDeviceInfo, interactiveOnly: Bool = false, diffFromPrevious: Bool = true, maxDepth: Int? = nil,
        frontmostBundleID: String? = nil, capturedAt: Date = Date()
    ) -> OhmDeviceSnapshot {
        let cap = effectiveDepthCap(for: device.id, requested: maxDepth)
        let simDevice = Self.lookupSimDevice(udid: device.udid ?? device.id)
        if let simDevice, let rawTree = Self.sendAccessibilityRequest(to: simDevice) {
            let rawNodes = Self.flattenAppleAccessibility(rawTree, maxDepth: cap)
            let filtered = interactiveOnly ? rawNodes.filter(\.isInteractive) : rawNodes
            if !filtered.isEmpty {
                let isTruncated = rawNodes.count >= Self.defaultMaxNodes
                recordDepth(for: device.id, requestedCap: cap, truncated: isTruncated)
                return commitSnapshot(
                    deviceID: device.id, platform: device.platform, elements: Self.assignRefs(filtered),
                    truncated: isTruncated, fallbackReason: nil, diffFromPrevious: diffFromPrevious,
                    capturedAt: capturedAt)
            }
        }
        let size = device.screenSize ?? CGSize(width: 393, height: 852)
        let meta = OhmDeviceElementRef(
            ref: "e1", role: "screen", label: frontmostBundleID ?? device.name,
            value: "\(Int(size.width))x\(Int(size.height))", bounds: CGRect(origin: .zero, size: size))
        let reason =
            simDevice == nil
            ? "CoreSimulator SimDevice handle unavailable; returning device metadata"
            : "SimDevice accessibility request returned no readable nodes; use screenshot with coordinate taps"
        return commitSnapshot(
            deviceID: device.id, platform: device.platform, elements: [meta], truncated: false,
            fallbackReason: reason, diffFromPrevious: diffFromPrevious, capturedAt: capturedAt)
    }

    // MARK: - Actions - Formatting & Diffing

    /// Formats compact ref lines or an incremental diff (`+`, `~`, `-`) when less than half of the tree changed.
    public static func formatSnapshot(
        elements: [OhmDeviceElementRef], previous: OhmDeviceSnapshot?, diffFromPrevious: Bool, truncated: Bool,
        fallbackReason: String?
    ) -> (text: String, isDiff: Bool, unchangedCount: Int) {
        if diffFromPrevious, let previous, !previous.elements.isEmpty {
            let beforeByRef = Dictionary(previous.elements.map { ($0.ref, formatLine($0)) }) { first, _ in first }
            let afterRefs = Set(elements.map(\.ref))
            var lines: [String] = []
            var changed = 0
            for element in elements {
                let line = formatLine(element)
                if beforeByRef[element.ref] == line { continue }
                changed += 1
                lines.append(beforeByRef[element.ref] == nil ? "+ \(line)" : "~ \(line)")
            }
            let removed = previous.elements.map(\.ref).filter { !afterRefs.contains($0) }
            if changed + removed.count <= max(8, elements.count / 2) {
                if !removed.isEmpty { lines.append("- " + removed.joined(separator: " ")) }
                var body = lines.isEmpty ? "Nothing changed." : lines.joined(separator: "\n")
                if truncated { body += "\n[truncated]" }
                return (body, true, max(0, elements.count - changed))
            }
        }
        var lines = elements.map(formatLine)
        if let fallbackReason { lines.append("# note: \(fallbackReason)") }
        if truncated { lines.append("[truncated]") }
        return (lines.joined(separator: "\n"), false, 0)
    }

    /// Formats one element into an ultra-compact single line (`e1 button "Sign In" (180,620 200x48)`).
    public static func formatLine(_ element: OhmDeviceElementRef) -> String {
        var parts = [element.ref, element.role]
        if let label = element.label { parts.append(quoted(label)) }
        if let value = element.value, value != element.label { parts.append("= " + quoted(value)) }
        if !element.isEnabled { parts.append("disabled") }
        if element.isFocused { parts.append("focused") }
        if element.isSelected { parts.append("selected") }
        if element.bounds.width > 0 || element.bounds.height > 0 {
            let b = element.bounds
            parts.append(
                "(\(Int(b.minX.rounded())),\(Int(b.minY.rounded())) \(Int(b.width.rounded()))x\(Int(b.height.rounded())))"
            )
        }
        return parts.joined(separator: " ")
    }

    /// Parses an Android bounds string like `"[0,120][1080,240]"`.
    public static func parseBounds(_ raw: String) -> CGRect? {
        UIAutomatorXMLParser.parseBounds(raw)
    }

    // MARK: - Actions - Depth Cache

    public func effectiveDepthCap(for key: String, requested: Int?) -> Int {
        if let requested { return max(Self.minDepthCap, requested) }
        return depthCache[key] ?? Self.defaultMaxDepth
    }

    public mutating func recordDepth(for key: String, requestedCap: Int, truncated: Bool) {
        depthCache[key] =
            truncated ? max(Self.minDepthCap, requestedCap - 2) : min(Self.defaultMaxDepth, requestedCap + 1)
        depthCacheOrder.removeAll { $0 == key }
        depthCacheOrder.append(key)
        while depthCacheOrder.count > Self.depthCacheLimit {
            depthCache.removeValue(forKey: depthCacheOrder.removeFirst())
        }
    }

    public func cachedDepthEntriesCount() -> Int { depthCache.count }
    public mutating func clearSnapshot(for deviceID: String) { previousSnapshots.removeValue(forKey: deviceID) }
    public func lastSnapshot(for deviceID: String) -> OhmDeviceSnapshot? { previousSnapshots[deviceID] }

    // MARK: - Actions - Private Helpers

    private mutating func commitSnapshot(
        deviceID: String, platform: OhmSimulatedPlatform, elements: [OhmDeviceElementRef], truncated: Bool,
        fallbackReason: String?, diffFromPrevious: Bool, capturedAt: Date
    ) -> OhmDeviceSnapshot {
        let formatted = Self.formatSnapshot(
            elements: elements, previous: previousSnapshots[deviceID], diffFromPrevious: diffFromPrevious,
            truncated: truncated, fallbackReason: fallbackReason)
        let snapshot = OhmDeviceSnapshot(
            deviceID: deviceID, platform: platform, elements: elements, text: formatted.text, isDiff: formatted.isDiff,
            unchangedCount: formatted.unchangedCount, truncated: truncated, fallbackReason: fallbackReason,
            capturedAt: capturedAt)
        previousSnapshots[deviceID] = snapshot
        return snapshot
    }

    private static func assignRefs(_ nodes: [RawAXNode]) -> [OhmDeviceElementRef] {
        nodes.enumerated().map { index, n in
            OhmDeviceElementRef(
                ref: "e\(index + 1)", role: n.role, label: n.label, value: n.value, resourceID: n.resourceID,
                bounds: n.bounds, depth: n.depth, isInteractive: n.isInteractive, isEnabled: n.isEnabled,
                isFocused: n.isFocused, isSelected: n.isSelected)
        }
    }

    private static func extractXMLPayload(from raw: String) -> String {
        guard let start = raw.range(of: "<?xml") ?? raw.range(of: "<hierarchy") else { return "" }
        guard let end = raw.range(of: "</hierarchy>", options: .backwards) else {
            return String(raw[start.lowerBound...])
        }
        return String(raw[start.lowerBound..<end.upperBound])
    }

    private static func quoted(_ text: String) -> String {
        "\""
            + text.replacingOccurrences(of: "\"", with: "'").split(whereSeparator: \.isNewline).joined(separator: " / ")
            + "\""
    }

    // MARK: - Actions - CoreSimulator Dynamic Lookup

    static func lookupSimDevice(udid: String) -> AnyObject? {
        guard NSClassFromString("SimServiceContext") != nil || coreSimulatorLoaded,
            let contextClass = NSClassFromString("SimServiceContext"),
            let sharedMethod = class_getClassMethod(
                contextClass, NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"))
        else { return nil }
        typealias SharedIMP =
            @convention(c) (AnyClass, Selector, NSString?, AutoreleasingUnsafeMutablePointer<NSError?>?)
            -> AnyObject?
        var error: NSError?
        let shared = unsafeBitCast(method_getImplementation(sharedMethod), to: SharedIMP.self)
        guard
            let context = shared(
                contextClass, NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"), nil, &error),
            let setMethod = class_getInstanceMethod(
                object_getClass(context), NSSelectorFromString("defaultDeviceSetWithError:"))
        else { return nil }
        typealias SetIMP =
            @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?)
            -> AnyObject?
        let getSet = unsafeBitCast(method_getImplementation(setMethod), to: SetIMP.self)
        guard let deviceSet = getSet(context, NSSelectorFromString("defaultDeviceSetWithError:"), &error),
            let devices = deviceSet.perform(NSSelectorFromString("devices"))?.takeUnretainedValue() as? [AnyObject]
        else { return nil }
        let udidSel = NSSelectorFromString("UDID")
        return devices.first { device in
            guard device.responds(to: udidSel),
                let value = device.perform(udidSel)?.takeUnretainedValue() as? NSUUID
            else { return false }
            return value.uuidString.caseInsensitiveCompare(udid) == .orderedSame
        }
    }

    private static func sendAccessibilityRequest(to device: AnyObject) -> Any? {
        let sel = NSSelectorFromString("sendAccessibilityRequestAsync:completionQueue:completionHandler:")
        guard let cls = object_getClass(device), let method = class_getInstanceMethod(cls, sel) else { return nil }
        typealias RequestIMP =
            @convention(c) (
                AnyObject, Selector, NSDictionary, DispatchQueue, @escaping @convention(block) (Any?) -> Void
            ) -> Void
        let call = unsafeBitCast(method_getImplementation(method), to: RequestIMP.self)
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: Any? }
        let box = Box()
        call(device, sel, ["command": "tree"], DispatchQueue(label: "com.ohm.device.ax", qos: .userInitiated)) {
            reply in
            box.value = reply
            semaphore.signal()
        }
        return semaphore.wait(timeout: .now() + 2.0) == .success ? box.value : nil
    }

    private static func flattenAppleAccessibility(_ payload: Any, maxDepth: Int) -> [RawAXNode] {
        var result: [RawAXNode] = []
        func visit(_ node: [String: Any], depth: Int) {
            guard depth <= maxDepth, result.count < defaultMaxNodes else { return }
            let role = (node["role"] as? String ?? node["type"] as? String ?? "element").lowercased()
            let label = (node["AXLabel"] as? String) ?? (node["label"] as? String) ?? (node["title"] as? String)
            let value = (node["AXValue"] as? String) ?? (node["value"] as? String)
            let frame = node["AXFrame"] as? [String: Any] ?? node["frame"] as? [String: Any]
            let bounds = CGRect(
                x: (frame?["X"] as? Double) ?? (frame?["x"] as? Double) ?? 0,
                y: (frame?["Y"] as? Double) ?? (frame?["y"] as? Double) ?? 0,
                width: (frame?["Width"] as? Double) ?? (frame?["width"] as? Double) ?? 0,
                height: (frame?["Height"] as? Double) ?? (frame?["height"] as? Double) ?? 0)
            let interactive = interactiveRoles.contains(role) || role.contains("button") || role.contains("field")
            if label != nil || value != nil || interactive {
                result.append(
                    RawAXNode(
                        role: role.replacingOccurrences(of: "ax", with: ""), label: label, value: value,
                        resourceID: node["AXUniqueId"] as? String, bounds: bounds, depth: depth,
                        isInteractive: interactive, isEnabled: (node["enabled"] as? Bool) ?? true,
                        isFocused: (node["focused"] as? Bool) ?? false,
                        isSelected: (node["selected"] as? Bool) ?? false))
            }
            if let children = node["children"] as? [[String: Any]] {
                for child in children { visit(child, depth: depth + 1) }
            }
        }
        if let root = payload as? [String: Any] {
            visit(root, depth: 0)
        } else if let list = payload as? [[String: Any]] {
            for item in list { visit(item, depth: 0) }
        }
        return result
    }
}
