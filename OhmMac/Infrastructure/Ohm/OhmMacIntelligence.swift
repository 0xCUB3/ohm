import Foundation
import OhmAgentRuntime

extension OhmIntelligenceHost {
    /// The Mac's Ohm: Ask runs here on the person's agents and drives the
    /// browser through `OhmOhmBrowserBridge`, and this Mac can host Device
    /// Link for its iPhone, iPad and other Macs.
    static func mac(_ application: BrowserMacApplication) -> OhmIntelligenceHost {
        OhmIntelligenceHost { [unowned application] in
            var backend: OhmMacAskBackend?
            let intelligence = OhmIntelligence(
                local: { _, memory in
                    backend = OhmMacAskBackend(browser: OhmOhmBrowserBridge(application: application), memory: memory)
                    return backend
                },
                hosting: { bridge, ask in OhmMacDeviceLinkHost(application: application, bridge: bridge, ask: ask) })
            intelligence.routines = backend?.routines
            return intelligence
        }
    }
}

extension BrowserMacApplication {
    /// Ohm's Ask and Device Link, or nil until the person first opens Ask or
    /// turns on hosting.
    var intelligence: OhmIntelligence? { ohm.intelligence }

    /// Opens the Ask tab in the Space `browser` shows, making Ohm's
    /// intelligence first.
    func openAsk(in browser: BrowserStore) {
        ohm.activate()
        browser.openAsk()
    }

    /// Ends every agent process Ask started and its socket at once, as the
    /// app quits; nothing waits for the agents to finish.
    func stopOhm() {
        guard intelligence != nil else { return }
        SubprocessLifecycle.terminateAllTrackedProcessGroupsSynchronously()
        Task { await ohm.shutdown() }
    }
}
