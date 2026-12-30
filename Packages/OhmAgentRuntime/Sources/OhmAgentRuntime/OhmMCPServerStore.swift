import Foundation
import OhmCore
import Synchronization

/// The MCP servers the person gave Ohm, in a file only they can read, since variables and headers may hold tokens.
public struct OhmMCPServerStore: Sendable {
    // MARK: - Static Variables

    /// Keeps a change from being lost to another that read the file before it.
    private static let lock = Mutex(())
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    /// Where Ohm keeps the servers. An isolated session has a file of its own.
    public static var defaultFileURL: URL {
        let isIsolated = ProcessInfo.processInfo.environment["OHM_ISOLATED_SESSION"] == "1"
        let folder =
            isIsolated
            ? FileManager.default.temporaryDirectory.appendingPathComponent(
                "ohm-isolated-\(getpid())", isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Ohm/Ask", isDirectory: true)
        return folder.appendingPathComponent("mcp-servers.json")
    }

    // MARK: - Variables

    public let fileURL: URL

    // MARK: - Initializers

    public init(fileURL: URL = OhmMCPServerStore.defaultFileURL) { self.fileURL = fileURL }

    // MARK: - Actions - Reading

    /// Every saved server, or none before the first is added. Throws when the file is there but can't be read, so a
    /// change never replaces servers it didn't see, or when another account could have written the commands in it.
    public func load() throws -> [OhmUserMCPServer] {
        guard let data = try PrivateFile.read(fileURL) else { return [] }
        return try JSONDecoder().decode([OhmUserMCPServer].self, from: data)
    }

    /// The servers agents get. One edited by hand into something Ohm wouldn't have saved is left out.
    public func enabledServers() -> [OhmUserMCPServer] {
        var names: Set<String> = []
        return ((try? load()) ?? []).filter { server in
            server.isEnabled && (try? server.validate()) != nil && names.insert(server.name.lowercased()).inserted
        }
    }

    // MARK: - Actions - Changing

    public func save(_ servers: [OhmUserMCPServer]) throws {
        try Self.lock.withLock { _ in try write(servers) }
    }

    @discardableResult
    public func add(_ server: OhmUserMCPServer) throws -> [OhmUserMCPServer] {
        try change { servers in
            try Self.check(server, against: servers)
            servers.append(server)
        }
    }

    /// Copies a server found in another agent's config, which stays as it is. A name in use here gets the agent's before
    /// it.
    @discardableResult
    public func add(_ found: DiscoveredExternalMCPServer) throws -> [OhmUserMCPServer] {
        try change { servers in
            var server = OhmUserMCPServer(
                name: found.name, transport: found.transport, sourceClient: found.sourceClient,
                sourceServerName: found.name)
            server.rename(apartFrom: servers)
            try Self.check(server, against: servers)
            servers.append(server)
        }
    }

    @discardableResult
    public func update(_ server: OhmUserMCPServer) throws -> [OhmUserMCPServer] {
        try change { servers in
            try Self.check(server, against: servers)
            guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return }
            servers[index] = server
        }
    }

    @discardableResult
    public func setEnabled(_ isEnabled: Bool, id: UUID) throws -> [OhmUserMCPServer] {
        try change { servers in
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
            servers[index].isEnabled = isEnabled
        }
    }

    /// Turns on the copy of `found`, which is the same in every part. Any other server of its name stays off.
    @discardableResult
    public func turnOn(_ found: DiscoveredExternalMCPServer) throws -> [OhmUserMCPServer] {
        try change { servers in
            guard let index = servers.firstIndex(where: { $0.transport == found.transport }) else { return }
            servers[index].isEnabled = true
        }
    }

    /// Makes the copy with `id` what `found` is now. It stays on or off.
    @discardableResult
    public func update(id: UUID, to found: DiscoveredExternalMCPServer) throws -> [OhmUserMCPServer] {
        try change { servers in
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
            servers[index].transport = found.transport
            try Self.check(servers[index], against: servers)
        }
    }

    @discardableResult
    public func remove(id: UUID) throws -> [OhmUserMCPServer] {
        try change { $0.removeAll { $0.id == id } }
    }

    private static func check(_ server: OhmUserMCPServer, against servers: [OhmUserMCPServer]) throws {
        try server.validate()
        let isTaken = servers.contains {
            $0.id != server.id && $0.name.caseInsensitiveCompare(server.name) == .orderedSame
        }
        if isTaken { throw OhmUserMCPServer.Invalid.duplicateName(server.name) }
    }

    private func change(_ edit: (inout [OhmUserMCPServer]) throws -> Void) throws -> [OhmUserMCPServer] {
        try Self.lock.withLock { _ in
            var servers = try load()
            try edit(&servers)
            try write(servers)
            return servers
        }
    }

    private func write(_ servers: [OhmUserMCPServer]) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PrivateFile.replace(fileURL, with: Self.encoder.encode(servers))
    }
}
