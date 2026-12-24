import AppKit
import Foundation
import OhmAgentRuntime

extension OhmIntelligenceHost {
    /// The Mac's Ohm: Ask runs here on the person's agents and drives the
    /// browser through `OhmOhmBrowserBridge`, and this Mac can host Device
    /// Link for its iPhone, iPad and other Macs.
    static func mac(_ application: BrowserMacApplication) -> OhmIntelligenceHost {
        OhmIntelligenceHost { [unowned application] in
            let browser = OhmOhmBrowserBridge(application: application)
            var host: OhmMacDeviceLinkHost?
            var localBackend: OhmMacAskBackend?
            let intelligence = OhmIntelligence(
                local: { bridge, memory in
                    bridge.installMacSleepObservers()
                    let backend = OhmMacAskBackend(browser: browser, memory: memory)
                    localBackend = backend
                    return backend
                },
                hosting: { bridge, ask in
                    host = OhmMacDeviceLinkHost(application: application, bridge: bridge, ask: ask)
                    return host
                },
                onMemoryPressure: {
                    await localBackend?.relieveMemoryPressure()
                    await OhmMenuBarWatcher.shared.relieveMemoryPressure()
                    await MainActor.run { browser.reapIdleAgentTabs(aggressively: true) }
                })
            localBackend?.makeOrchestrationHost = { [weak ask = intelligence.ask] threadID, turnID in
                ask?.orchestrationHost(for: threadID, turnID: turnID)
            }
            intelligence.ask.sendChat = { [weak host] in
                await host?.send($0) ?? .refused(String(localized: "Ask is closing."))
            }
            intelligence.ask.openLink = {
                browser.openLink($0, from: $1, inBackground: NSEvent.modifierFlags.contains(.command))
            }
            intelligence.ask.readFolder = WorkspaceFolderFacts.facts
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
