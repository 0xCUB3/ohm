import Foundation
import OhmAgentRuntime

extension OhmMCPServerStore {
    // MARK: - Static Variables

    /// This Ohm's servers. A test launch has a file of its own, so it never touches the person's.
    nonisolated static let ohm = OhmMCPServerStore(fileURL: OhmLocalArchive<Data>("Ask", "mcp-servers.json").url)
}

extension ExternalAgentMCPDiscovery {
    // MARK: - Static Variables

    /// The configs of the agents on this Mac. A test launch looks in a folder of its own, not in the person's home.
    nonisolated static let ohm =
        BrowserLaunchEnvironment.current.requiresIsolation
        ? ExternalAgentMCPDiscovery(homeDirectory: OhmLocalArchive<Data>("Ask", "Agent Home").url)
        : ExternalAgentMCPDiscovery()
}
