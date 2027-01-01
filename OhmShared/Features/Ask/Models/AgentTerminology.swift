import SwiftUI

/// Device-local names for the interface. Chats and the core keep their original vocabulary.
@MainActor
@Observable
final class AgentTerminology {
    // MARK: - Static Variables

    static let shared = AgentTerminology()
    private static let storageKey = "ohm.ask.clankerMode"

    // MARK: - Variables

    private let defaults: UserDefaults
    var clankerMode: Bool {
        didSet {
            defaults.set(clankerMode, forKey: Self.storageKey)
            #if os(iOS)
                shareWithNoticeExtension()
            #endif
        }
    }

    var title: String { clankerMode ? String(localized: "Clankers") : String(localized: "Agents") }
    var hide: LocalizedStringResource { clankerMode ? "Hide Clankers" : "Hide Agents" }
    var permissions: LocalizedStringKey { clankerMode ? "Clanker permissions" : "Agent permissions" }
    var subagent: String { clankerMode ? String(localized: "Mini-Clanker") : String(localized: "Subagent") }
    var subagents: String { clankerMode ? String(localized: "Mini-Clankers") : String(localized: "Subagents") }
    var stopSubagent: LocalizedStringKey { clankerMode ? "Stop Mini-Clanker" : "Stop Subagent" }
    var unavailable: LocalizedStringKey { clankerMode ? "Clankers Unavailable" : "Agents Unavailable" }
    var switchToAgents: LocalizedStringKey { clankerMode ? "Switch to Clankers" : "Switch to Agents" }
    var openInTab: String {
        clankerMode ? String(localized: "Open Clankers in Tab") : String(localized: "Open Agents in Tab")
    }
    var agentTabs: LocalizedStringKey { clankerMode ? "Clanker Tabs" : "Agent Tabs" }

    // MARK: - Initializers

    init(defaults: UserDefaults = BrowserLaunchEnvironment.current.deviceDefaults) {
        self.defaults = defaults
        clankerMode = defaults.bool(forKey: Self.storageKey)
        #if os(iOS)
            shareWithNoticeExtension()
        #endif
    }

    #if os(iOS)
        private func shareWithNoticeExtension() {
            guard defaults === UserDefaults.standard, !BrowserLaunchEnvironment.current.requiresIsolation else {
                return
            }
            AgentActivitySettings.sharedClankerMode = clankerMode
        }
    #endif

    // MARK: - Actions - Subagents

    nonisolated static func approval(_ count: Int, clankerMode: Bool) -> String {
        if clankerMode {
            return count == 1
                ? String(localized: "Mini-Clanker needs approval")
                : String(localized: "\(count) mini-clankers need approval")
        }
        return count == 1
            ? String(localized: "Subagent needs approval")
            : String(localized: "\(count) subagents need approval")
    }

    nonisolated static func waiting(on count: Int, clankerMode: Bool) -> String {
        if clankerMode {
            return count == 1
                ? String(localized: "Waiting on 1 mini-clanker")
                : String(localized: "Waiting on \(count) mini-clankers")
        }
        return count == 1
            ? String(localized: "Waiting on 1 subagent") : String(localized: "Waiting on \(count) subagents")
    }

    func subagentCount(_ total: Int) -> String {
        if clankerMode {
            return total == 1 ? String(localized: "1 mini-clanker") : String(localized: "\(total) mini-clankers")
        }
        return total == 1 ? String(localized: "1 subagent") : String(localized: "\(total) subagents")
    }
}
