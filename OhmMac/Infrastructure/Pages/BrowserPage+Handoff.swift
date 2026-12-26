import AppKit

extension BrowserPage {
    var handoffProbe: OhmPageProbeExecutor {
        OhmPageProbeExecutor(page: OhmEnginePageScripts(page: enginePage, timeout: .seconds(5)))
    }

    /// Scrolls, keyboard navigation and scrubbing in either engine.
    func observeHandoffMovement(_ moved: @escaping @MainActor () -> Void) -> () -> Void {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyUp, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated {
                if let window = self?.nativeView.window, window === event.window { moved() }
            }
            return event
        }
        return { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
