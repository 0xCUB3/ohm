import Foundation

// MARK: - Types

/// Whether Ohm has a copy of a server found in an agent's config.
public enum DiscoveredMCPServerStatus: Sendable, Equatable {
    case notAdded
    /// The copy, which is the same to the letter, is off or on.
    case addedDisabled
    case addedEnabled
    /// The copy with this ID came from the server but runs or reaches something else now.
    case changed(UUID)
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

    /// Only a server that is the same in every part, whoever it came from, is a copy. One of the same origin and name
    /// may run another program.
    public func status(among servers: [OhmUserMCPServer]) -> DiscoveredMCPServerStatus {
        let copies = servers.filter { $0.transport == transport }
        if !copies.isEmpty { return copies.contains(where: \.isEnabled) ? .addedEnabled : .addedDisabled }
        let names = [name, "\(sourceClient.rawValue)-\(name)"].map(OhmUserMCPServer.sanitizedName)
        return servers.first { $0.sourceClient == sourceClient && names.contains($0.name) }.map { .changed($0.id) }
            ?? .notAdded
    }
}
