import CoreGraphics
import Foundation
import ObjectiveC

// MARK: - Types

/// One ref-indexed UI element extracted from a simulated or physical device hierarchy.
public struct OhmDeviceElementRef: Codable, Sendable, Hashable {
    public let ref, role: String
    public let label, value, resourceID: String?
    public let bounds: CGRect
    public let depth: Int
    public let isInteractive, isEnabled, isFocused, isSelected: Bool
    public var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    public init(
        ref: String, role: String, label: String? = nil, value: String? = nil, resourceID: String? = nil,
        bounds: CGRect, depth: Int = 0, isInteractive: Bool = true, isEnabled: Bool = true,
        isFocused: Bool = false, isSelected: Bool = false
    ) {
        (self.ref, self.role, self.label, self.value, self.resourceID) = (ref, role, label, value, resourceID)
        (self.bounds, self.depth) = (bounds, depth)
        (self.isInteractive, self.isEnabled, self.isFocused, self.isSelected) = (
            isInteractive, isEnabled, isFocused, isSelected
        )
    }
}

/// Compact ref-indexed accessibility snapshot returned by `OhmDeviceAXBridge` and `OhmDeviceController`.
public struct OhmDeviceSnapshot: Codable, Sendable, Equatable {
    public let deviceID: String
    public let platform: OhmSimulatedPlatform
    public let elements: [OhmDeviceElementRef]
    public let text: String
    public let isDiff, truncated: Bool
    public let unchangedCount: Int
    public let fallbackReason: String?
    public let capturedAt: Date

    public init(
        deviceID: String, platform: OhmSimulatedPlatform, elements: [OhmDeviceElementRef], text: String,
        isDiff: Bool = false, unchangedCount: Int = 0, truncated: Bool = false, fallbackReason: String? = nil,
        capturedAt: Date = Date()
    ) {
        (self.deviceID, self.platform, self.elements, self.text) = (deviceID, platform, elements, text)
        (self.isDiff, self.unchangedCount, self.truncated) = (isDiff, unchangedCount, truncated)
        (self.fallbackReason, self.capturedAt) = (fallbackReason, capturedAt)
    }

    public func element(ref: String) -> OhmDeviceElementRef? {
        let normalized = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        return elements.first { $0.ref == normalized }
    }
}

private struct RawAXNode {
    let role: String
    let label, value, resourceID: String?
    let bounds: CGRect
    let depth: Int
    let isInteractive, isEnabled, isFocused, isSelected: Bool
}

private final class UIAutomatorXMLParser: NSObject, XMLParserDelegate {
    private static let boundsPattern = try? NSRegularExpression(pattern: #"\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]"#)
    private static let roleMappings: [(String, String)] = [
        ("edittext", "input"), ("textfield", "input"), ("button", "button"), ("switch", "switch"),
        ("toggle", "switch"), ("checkbox", "checkbox"), ("radiobutton", "radio"), ("textview", "text"),
        ("imageview", "image"), ("image", "image"), ("scrollview", "scroll"), ("recyclerview", "list"),
        ("listview", "list"), ("webview", "web"),
    ]
    private(set) var nodes: [RawAXNode] = []
    private(set) var truncated = false
    private var currentDepth = 0
    private let maxDepth, maxNodes: Int

    init(maxDepth: Int, maxNodes: Int) { (self.maxDepth, self.maxNodes) = (maxDepth, maxNodes) }

    static func parseBounds(_ raw: String) -> CGRect? {
        guard let m = boundsPattern?.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) else { return nil }
        let nums = (1...4).compactMap { Range(m.range(at: $0), in: raw).flatMap { Double(raw[$0]) } }
        guard nums.count == 4 else { return nil }
        return CGRect(x: nums[0], y: nums[1], width: max(0, nums[2] - nums[0]), height: max(0, nums[3] - nums[1]))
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
        let short = ((attrs["class"] ?? "").split(separator: ".").last.map(String.init) ?? "").lowercased()
        let role = Self.roleMappings.first { short.contains($0.0) }?.1 ?? (short.isEmpty ? "view" : short)
        let (text, desc) = (Self.clean(attrs["text"]), Self.clean(attrs["content-desc"]))
        let label = text ?? desc
        let value = attrs["checked"] == "true" ? "checked" : (text != nil && desc != nil && desc != text ? desc : nil)
        let interactive =
            attrs["clickable"] == "true" || attrs["checkable"] == "true" || attrs["scrollable"] == "true"
            || OhmDeviceAXBridge.interactiveRoles.contains(role) || (attrs["focusable"] == "true" && role == "input")
        guard label != nil || interactive || role == "image" else { return }
        nodes.append(
            RawAXNode(
                role: role, label: label, value: value, resourceID: Self.clean(attrs["resource-id"]),
                bounds: attrs["bounds"].flatMap(Self.parseBounds) ?? .zero, depth: currentDepth,
                isInteractive: interactive, isEnabled: attrs["enabled"] != "false",
                isFocused: attrs["focused"] == "true", isSelected: attrs["selected"] == "true"))
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
    ) {
        if elementName == "node" { currentDepth = max(0, currentDepth - 1) }
    }

    private static func clean(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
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
    private static let coreSimLoaded: Bool =
        dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_LAZY) != nil

    // MARK: - Variables

    private var depthCache: [String: Int] = [:]
    private var depthCacheOrder: [String] = []
    private var previousSnapshots: [String: OhmDeviceSnapshot] = [:]

    // MARK: - Initializers

    public init() {}

    // MARK: - Actions - Snapshots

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
        let nodes = interactiveOnly ? delegate.nodes.filter(\.isInteractive) : delegate.nodes
        return commitSnapshot(
            deviceID: deviceID, platform: .android, elements: Self.assignRefs(nodes), truncated: delegate.truncated,
            fallbackReason: xml.isEmpty ? "No XML hierarchy returned by uiautomator" : nil,
            diffFromPrevious: diffFromPrevious, capturedAt: capturedAt)
    }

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
                let truncated = rawNodes.count >= Self.defaultMaxNodes
                recordDepth(for: device.id, requestedCap: cap, truncated: truncated)
                return commitSnapshot(
                    deviceID: device.id, platform: device.platform, elements: Self.assignRefs(filtered),
                    truncated: truncated, fallbackReason: nil, diffFromPrevious: diffFromPrevious,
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

    public static func formatSnapshot(
        elements: [OhmDeviceElementRef], previous: OhmDeviceSnapshot?, diffFromPrevious: Bool, truncated: Bool,
        fallbackReason: String?
    ) -> (text: String, isDiff: Bool, unchangedCount: Int) {
        if diffFromPrevious, let previous, !previous.elements.isEmpty {
            let before = Dictionary(previous.elements.map { ($0.ref, formatLine($0)) }) { first, _ in first }
            let afterRefs = Set(elements.map(\.ref))
            var lines: [String] = []
            var changed = 0
            for el in elements {
                let line = formatLine(el)
                if before[el.ref] == line { continue }
                changed += 1
                lines.append(before[el.ref] == nil ? "+ \(line)" : "~ \(line)")
            }
            let removed = previous.elements.map(\.ref).filter { !afterRefs.contains($0) }
            if changed + removed.count <= max(8, elements.count / 2) {
                if !removed.isEmpty { lines.append("- " + removed.joined(separator: " ")) }
                let body =
                    (lines.isEmpty ? "Nothing changed." : lines.joined(separator: "\n"))
                    + (truncated ? "\n[truncated]" : "")
                return (body, true, max(0, elements.count - changed))
            }
        }
        var lines = elements.map(formatLine)
        if let fallbackReason { lines.append("# note: \(fallbackReason)") }
        if truncated { lines.append("[truncated]") }
        return (lines.joined(separator: "\n"), false, 0)
    }

    public static func formatLine(_ element: OhmDeviceElementRef) -> String {
        var parts = [element.ref, element.role]
        if let label = element.label { parts.append(quoted(label)) }
        if let value = element.value, value != element.label { parts.append("= " + quoted(value)) }
        if !element.isEnabled { parts.append("disabled") }
        if element.isFocused { parts.append("focused") }
        if element.isSelected { parts.append("selected") }
        let b = element.bounds
        if b.width > 0 || b.height > 0 {
            parts.append(
                "(\(Int(b.minX.rounded())),\(Int(b.minY.rounded())) \(Int(b.width.rounded()))x\(Int(b.height.rounded())))"
            )
        }
        return parts.joined(separator: " ")
    }

    public static func parseBounds(_ raw: String) -> CGRect? { UIAutomatorXMLParser.parseBounds(raw) }

    // MARK: - Actions - Depth Cache

    public func effectiveDepthCap(for key: String, requested: Int?) -> Int {
        requested.map { max(Self.minDepthCap, $0) } ?? depthCache[key] ?? Self.defaultMaxDepth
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
        let fmt = Self.formatSnapshot(
            elements: elements, previous: previousSnapshots[deviceID], diffFromPrevious: diffFromPrevious,
            truncated: truncated, fallbackReason: fallbackReason)
        let snap = OhmDeviceSnapshot(
            deviceID: deviceID, platform: platform, elements: elements, text: fmt.text, isDiff: fmt.isDiff,
            unchangedCount: fmt.unchangedCount, truncated: truncated, fallbackReason: fallbackReason,
            capturedAt: capturedAt)
        previousSnapshots[deviceID] = snap
        return snap
    }

    private static func assignRefs(_ nodes: [RawAXNode]) -> [OhmDeviceElementRef] {
        nodes.enumerated().map {
            OhmDeviceElementRef(
                ref: "e\($0 + 1)", role: $1.role, label: $1.label, value: $1.value, resourceID: $1.resourceID,
                bounds: $1.bounds, depth: $1.depth, isInteractive: $1.isInteractive, isEnabled: $1.isEnabled,
                isFocused: $1.isFocused, isSelected: $1.isSelected)
        }
    }

    private static func extractXMLPayload(from raw: String) -> String {
        guard let start = raw.range(of: "<?xml") ?? raw.range(of: "<hierarchy") else { return "" }
        let end = raw.range(of: "</hierarchy>", options: .backwards)?.upperBound ?? raw.endIndex
        return String(raw[start.lowerBound..<end])
    }

    private static func quoted(_ text: String) -> String {
        let clean = text.replacingOccurrences(of: "\"", with: "'")
            .split(whereSeparator: \.isNewline).joined(separator: " / ")
        return "\"\(clean)\""
    }

    // MARK: - Actions - CoreSimulator Dynamic Lookup

    static func lookupSimDevice(udid: String) -> AnyObject? {
        let sharedSel = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:")
        let setSel = NSSelectorFromString("defaultDeviceSetWithError:")
        let udidSel = NSSelectorFromString("UDID")
        guard NSClassFromString("SimServiceContext") != nil || coreSimLoaded,
            let ctxCls = NSClassFromString("SimServiceContext"),
            let sharedM = class_getClassMethod(ctxCls, sharedSel)
        else { return nil }
        typealias SharedIMP =
            @convention(c) (AnyClass, Selector, NSString?, AutoreleasingUnsafeMutablePointer<NSError?>?) -> AnyObject?
        typealias SetIMP =
            @convention(c) (AnyObject, Selector, AutoreleasingUnsafeMutablePointer<NSError?>?) -> AnyObject?
        var error: NSError?
        guard
            let ctx = unsafeBitCast(method_getImplementation(sharedM), to: SharedIMP.self)(
                ctxCls, sharedSel, nil, &error),
            let setM = class_getInstanceMethod(object_getClass(ctx), setSel),
            let set = unsafeBitCast(method_getImplementation(setM), to: SetIMP.self)(ctx, setSel, &error),
            let devices = set.perform(NSSelectorFromString("devices"))?.takeUnretainedValue() as? [AnyObject]
        else { return nil }
        return devices.first {
            $0.responds(to: udidSel)
                && ($0.perform(udidSel)?.takeUnretainedValue() as? NSUUID)?.uuidString.caseInsensitiveCompare(udid)
                    == .orderedSame
        }
    }

    private static func sendAccessibilityRequest(to device: AnyObject) -> Any? {
        let sel = NSSelectorFromString("sendAccessibilityRequestAsync:completionQueue:completionHandler:")
        guard let method = class_getInstanceMethod(object_getClass(device), sel) else { return nil }
        typealias RequestIMP =
            @convention(c) (
                AnyObject, Selector, NSDictionary, DispatchQueue, @escaping @convention(block) (Any?) -> Void
            ) -> Void
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: Any? }
        let box = Box()
        unsafeBitCast(method_getImplementation(method), to: RequestIMP.self)(
            device, sel, ["command": "tree"], DispatchQueue(label: "com.ohm.device.ax", qos: .userInitiated)
        ) {
            box.value = $0
            sem.signal()
        }
        return sem.wait(timeout: .now() + 2.0) == .success ? box.value : nil
    }

    private static func flattenAppleAccessibility(_ payload: Any, maxDepth: Int) -> [RawAXNode] {
        var result: [RawAXNode] = []
        func visit(_ node: [String: Any], depth: Int) {
            guard depth <= maxDepth, result.count < defaultMaxNodes else { return }
            let role = (node["role"] as? String ?? node["type"] as? String ?? "element").lowercased()
            let label = (node["AXLabel"] ?? node["label"] ?? node["title"]) as? String
            let value = (node["AXValue"] ?? node["value"]) as? String
            let f = (node["AXFrame"] ?? node["frame"]) as? [String: Any]
            let n: (String, String) -> Double = { ((f?[$0] ?? f?[$1]) as? Double) ?? 0 }
            let bounds = CGRect(
                x: n("X", "x"), y: n("Y", "y"), width: n("Width", "width"), height: n("Height", "height"))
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
            for child in (node["children"] as? [[String: Any]]) ?? [] { visit(child, depth: depth + 1) }
        }
        for item in (payload as? [[String: Any]]) ?? (payload as? [String: Any]).map({ [$0] }) ?? [] {
            visit(item, depth: 0)
        }
        return result
    }
}
