import Foundation

// MARK: - Types

/// Whether Ohm has a copy of a server found in an agent's config.
public enum DiscoveredMCPServerStatus: Sendable, Equatable {
    case notAdded
    case addedDisabled(UUID)
    case addedEnabled(UUID)
}

/// An MCP server in the config of another agent on this Mac.
public struct DiscoveredExternalMCPServer: Sendable, Equatable, Identifiable {
    // MARK: - Variables

    public let sourceClient: ExternalAgentClient
    public let name: String
    public let transport: OhmUserMCPServer.Transport
    public let isDisabledInSource: Bool

    public var id: String { "\(sourceClient.rawValue)/\(name)" }
    public var summary: String { transport.summary }
    public var isStdio: Bool { if case .stdio = transport { true } else { false } }

    // MARK: - Actions

    /// A copy is the same server by its command or address, whoever it came from, or by its origin once edited.
    public func status(among servers: [OhmUserMCPServer]) -> DiscoveredMCPServerStatus {
        let name = OhmUserMCPServer.sanitizedName(name)
        let copy =
            servers.first { $0.transport == transport }
            ?? servers.first {
                $0.sourceClient == sourceClient && [name, "\(sourceClient.rawValue)-\(name)"].contains($0.name)
            }
        return copy.map { $0.isEnabled ? .addedEnabled($0.id) : .addedDisabled($0.id) } ?? .notAdded
    }
}
