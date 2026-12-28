import AppKit
import ApplicationServices
import CoreGraphics
import Darwin

/// All private macOS calls used by computer use, looked up at runtime with public fallbacks when missing.
enum OhmMacComputerSPI {
    // MARK: - Types

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias ResponsiblePIDFn = @convention(c) (pid_t) -> pid_t
    private typealias GetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias GetProcessPIDFn =
        @convention(c) (
            UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>
        ) -> OSStatus
    private typealias SLSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias CGSCopySpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias AXCopyHierarchyFn =
        @convention(c) (
            AXUIElement, CFArray, CFDictionary?, UnsafeMutablePointer<CFDictionary?>
        ) -> AXError
    private typealias SLSHWCaptureFn =
        @convention(c) (
            Int32, UnsafePointer<CGWindowID>, Int, UInt32, CGRect
        ) -> Unmanaged<CFArray>?

    // MARK: - Static Variables

    private nonisolated(unsafe) static let skyLight = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let axGetWindow = lookup("_AXUIElementGetWindow", as: AXGetWindowFn.self)
    private static let responsiblePIDFn = lookup(
        "responsibility_get_pid_responsible_for_pid", as: ResponsiblePIDFn.self)
    private static let frontProcessFn = lookup("GetFrontProcess", as: GetFrontProcessFn.self)
    private static let processPIDFn = lookup("GetProcessPID", as: GetProcessPIDFn.self)
    private static let mainConnectionFn = lookup(
        "SLSMainConnectionID", in: skyLight, as: SLSMainConnectionIDFn.self)
    private static let copySpacesFn = lookup(
        "CGSCopySpacesForWindows", in: skyLight, as: CGSCopySpacesFn.self)
    private static let axCopyHierarchyFn = lookup(
        "_AXUIElementCopyHierarchy", as: AXCopyHierarchyFn.self)
    private static let slsCaptureFn = lookup(
        "SLSHWCaptureWindowListInRect", in: skyLight, as: SLSHWCaptureFn.self)

    // MARK: - Actions

    /// Window server ID owning `element`, or nil when the SPI is absent or fails.
    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let axGetWindow else { return nil }
        var id: CGWindowID = 0
        guard axGetWindow(element, &id) == .success, id != kCGNullWindowID else { return nil }
        return id
    }

    /// Responsible owning PID for an XPC helper process (such as Open/Save panels), or nil.
    static func responsiblePID(for pid: pid_t) -> pid_t? {
        guard let responsiblePIDFn else { return nil }
        let owner = responsiblePIDFn(pid)
        return owner > 0 ? owner : nil
    }

    /// Window-server frontmost application (avoids main-thread lag), falling back to `NSWorkspace`.
    static var frontApp: NSRunningApplication? {
        var psn = ProcessSerialNumber()
        var pid: pid_t = 0
        if let frontProcessFn, let processPIDFn,
            frontProcessFn(&psn) == noErr, processPIDFn(&psn, &pid) == noErr
        {
            return NSRunningApplication(processIdentifier: pid)
        }
        return NSWorkspace.shared.frontmostApplication
    }

    /// Space IDs containing `windowID`, or nil when SkyLight is unavailable.
    static func spaces(for windowID: CGWindowID) -> [Int]? {
        guard let mainConnectionFn, let copySpacesFn else { return nil }
        let cid = mainConnectionFn()
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let raw = copySpacesFn(cid, 0x7, ids)?.takeRetainedValue() else { return nil }
        return (raw as? [NSNumber])?.map(\.intValue)
    }

    /// Optional single-IPC hierarchy fetch for an AX subtree; returns nil when absent so callers fall back cleanly.
    static func copyHierarchy(
        of root: AXUIElement, attributes: [String], options: [String: Any]? = nil
    ) -> [String: Any]? {
        guard let axCopyHierarchyFn else { return nil }
        var result: CFDictionary?
        let err = axCopyHierarchyFn(root, attributes as CFArray, options as CFDictionary?, &result)
        guard err == .success, let dict = result as? [String: Any] else { return nil }
        return dict
    }

    /// Optional SkyLight fallback capture for off-Space windows when ScreenCaptureKit fails.
    static func captureWindow(_ windowID: CGWindowID, rect: CGRect = .null) -> CGImage? {
        guard let mainConnectionFn, let slsCaptureFn else { return nil }
        var id = windowID
        let cid = mainConnectionFn()
        guard let list = slsCaptureFn(cid, &id, 1, 0x0, rect)?.takeRetainedValue() as? [Any],
            let first = list.first, CFGetTypeID(first as CFTypeRef) == CGImage.typeID
        else { return nil }
        return (first as! CGImage)
    }

    private static func lookup<T>(_ name: String, in handle: UnsafeMutableRawPointer? = nil, as type: T.Type) -> T? {
        let dlDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(handle ?? dlDefault, name) else { return nil }
        return unsafeBitCast(sym, to: type)
    }
}
