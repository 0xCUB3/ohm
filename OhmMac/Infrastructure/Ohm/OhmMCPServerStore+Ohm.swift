import Foundation
import OhmAgentRuntime

extension OhmMCPServerStore {
    // MARK: - Static Variables

    /// This Ohm's servers. A test launch has a file of its own, so it never touches the person's.
    nonisolated static let ohm = OhmMCPServerStore(fileURL: OhmLocalArchive<Data>("Ask", "mcp-servers.json").url)
}
