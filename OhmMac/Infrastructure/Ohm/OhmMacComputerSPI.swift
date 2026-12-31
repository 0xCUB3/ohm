import AppKit
import ApplicationServices
import CoreGraphics
import Darwin

/// All private macOS calls used by computer use, looked up at runtime with public fallbacks when missing.
enum OhmMacComputerSPI {
    // MARK: - Types

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias GetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias GetProcessPIDFn =
        @convention(c) (
            UnsafePointer<ProcessSerialNumber>, UnsafeMutablePointer<pid_t>
        ) -> OSStatus
    private typealias SetWindowLocationFn = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias SLSMainConnectionIDFn = @convention(c) () -> Int32
    private typealias SLSHWCaptureFn =
        @convention(c) (
            Int32, UnsafePointer<CGWindowID>, Int, UInt32, CGRect
        ) -> Unmanaged<CFArray>?

    // MARK: - Static Variables

    private nonisolated(unsafe) static let skyLight = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let axGetWindow = lookup("_AXUIElementGetWindow", as: AXGetWindowFn.self)
    private static let frontProcessFn = lookup("GetFrontProcess", as: GetFrontProcessFn.self)
    private static let processPIDFn = lookup("GetProcessPID", as: GetProcessPIDFn.self)
    private static let setWindowLocationFn = lookup("CGEventSetWindowLocation", as: SetWindowLocationFn.self)
    private static let mainConnectionFn = lookup(
        "SLSMainConnectionID", in: skyLight, as: SLSMainConnectionIDFn.self)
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

    /// Places `event` in its window apart from where it is on screen, or answers false when the SPI is absent.
    static func setWindowLocation(_ location: CGPoint, of event: CGEvent) -> Bool {
        guard let setWindowLocationFn else { return false }
        setWindowLocationFn(event, location)
        return true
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
