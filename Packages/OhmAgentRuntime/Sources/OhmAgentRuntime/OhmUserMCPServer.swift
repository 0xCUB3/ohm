import CryptoKit
import Foundation

/// An MCP server the person gave Ohm, which the agents Ohm runs get beside Ohm's own.
public struct OhmUserMCPServer: Codable, Sendable, Equatable, Identifiable {
    // MARK: - Types

    /// How a server at an address talks: streamable HTTP, or the older server-sent events.
    public enum RemoteKind: String, Codable, Sendable, CaseIterable {
        case http
        case sse
    }

    public enum Transport: Codable, Sendable, Equatable {
        case stdio(command: String, args: [String], env: [String: String])
        case http(url: String, headers: [String: String], kind: RemoteKind)
    }

    /// Why Ohm can't keep a server as it is.
    public enum Invalid: LocalizedError, Sendable, Equatable {
        case missingName
        case reservedName(String)
        case duplicateName(String)
        case missingCommand
        // What was entered may hold a credential, so these don't repeat it.
        case invalidURL
        case invalidVariable
        case invalidHeader

        public var errorDescription: String? {
            switch self {
            case .missingName: "Give the server a name."
            case .reservedName(let name): "“\(name)” is kept for Ohm’s own server. Choose another name."
            case .duplicateName(let name): "There is already a server named “\(name)”."
            case .missingCommand: "Enter the command that starts the server."
            case .invalidURL: "Enter an address that starts with http:// or https://."
            case .invalidVariable: "The name of a variable can hold only letters, digits and _."
            case .invalidHeader: "One of the headers isn’t valid."
            }
        }
    }

    // MARK: - Static Variables

    private static let nameCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    private static let headerCharacters = nameCharacters.union(CharacterSet(charactersIn: "!#$%&'*+.^`|~"))
    private static let maxNameLength = 48
    private static let fingerprintEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    // MARK: - Variables

    public let id: UUID
    /// The key agents know the server by. It holds only letters, digits, `_` and `-`, which every agent takes as is.
    public private(set) var name: String
    public var transport: Transport
    public var isEnabled: Bool
    /// The agent whose config the server was copied from.
    public var sourceClient: ExternalAgentClient?
    /// What the server is called there, which `name` may differ from.
    public var sourceServerName: String?

    public var isStdio: Bool { if case .stdio = transport { true } else { false } }

    /// The command line or address to show, without anything that could be a credential.
    public var summary: String { transport.summary }

    /// Whether an agent could take a tool of this server for one of Ohm's. Ohm's tools need no approval, and the rules
    /// that say so go by a prefix, such as `mcp__ohm__` or `ohm_`.
    var hasReservedName: Bool { Self.isReserved(name) }

    // MARK: - Initializers

    public init(
        id: UUID = UUID(), name: String, transport: Transport, isEnabled: Bool = true,
        sourceClient: ExternalAgentClient? = nil, sourceServerName: String? = nil
    ) {
        self.id = id
        self.name = Self.sanitizedName(name)
        self.transport = transport
        self.isEnabled = isEnabled
        self.sourceClient = sourceClient
        self.sourceServerName = sourceServerName
    }

    // MARK: - Actions - Naming

    static func sanitizedName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(
            String.UnicodeScalarView(trimmed.unicodeScalars.map { nameCharacters.contains($0) ? $0 : "_" })
                .prefix(maxNameLength))
    }

    private static func isReserved(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == ExternalAgentSetup.serverName || name.hasPrefix("\(ExternalAgentSetup.serverName)_")
    }

    /// Takes a name none of `others` has, telling servers of one name apart by the agent they came from.
    mutating func rename(apartFrom others: [OhmUserMCPServer]) {
        let taken = Set(others.map { $0.name.lowercased() })
        func isFree(_ name: String) -> Bool { !Self.isReserved(name) && !taken.contains(name.lowercased()) }
        guard !isFree(name) else { return }
        name = Self.uniqueName(
            Self.sanitizedName("\(sourceClient?.rawValue ?? "my")-\(name)"), suffix: "-", where: isFree)
    }

    /// `base` when it is free, or else with `suffix` and a number, cut short so that the whole is never too long.
    static func uniqueName(_ base: String, suffix: String, where isFree: (String) -> Bool) -> String {
        var (name, number) = (base, 1)
        while !isFree(name) {
            number += 1
            let ending = suffix + (suffix.last == "-" || number > 2 ? "\(number)" : "")
            name = base.prefix(maxNameLength - ending.count) + ending
        }
        return name
    }

    // MARK: - Actions - Arguments

    /// `words` as a person types them in a shell, which `words(in:)` reads back as they were.
    public static func commandLine(of words: [String]) -> String {
        words.map(ExternalAgentSetup.shellQuote).joined(separator: " ")
    }

    public static func words(in commandLine: String) -> [String] { HarnessToolKind.shellTokens(from: commandLine) }

    // MARK: - Actions - Validation

    /// Throws when the server can't run or could pass for Ohm's own.
    public func validate() throws(Invalid) {
        guard !name.isEmpty else { throw .missingName }
        // A name read from the file never went through `init`.
        guard name == Self.sanitizedName(name), !hasReservedName else { throw .reservedName(name) }
        switch transport {
        case .stdio(let command, _, let env):
            guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw .missingCommand }
            for (name, value) in env where name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) == nil || value.contains("\0")
            {
                throw .invalidVariable
            }
        case .http(let url, let headers, _):
            guard let components = URLComponents(string: url),
                ["http", "https"].contains(components.scheme?.lowercased()),
                components.host?.isEmpty == false
            else { throw .invalidURL }
            for (name, value) in headers
            where name.isEmpty || !name.unicodeScalars.allSatisfy(Self.headerCharacters.contains)
                || value.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" })
            {
                throw .invalidHeader
            }
        }
    }

    // MARK: - Actions - Sessions

    /// Names what `servers` would give an agent, so a warm session started with others isn't used again. It is a digest,
    /// since the servers may hold tokens.
    static func fingerprint(of servers: [OhmUserMCPServer]) -> String {
        guard !servers.isEmpty else { return "" }
        var hash = SHA256()
        for server in servers.sorted(by: { $0.name < $1.name }) {
            hash.update(data: Data("\(server.name)\0".utf8))
            hash.update(data: (try? fingerprintEncoder.encode(server.transport)) ?? Data())
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The server with each `${NAME}` or `${NAME:-default}` replaced by that variable's value. A variable or header that
    /// needs one that isn't set is left out, so no server is sent the placeholder.
    func resolved(in environment: [String: String] = ProcessInfo.processInfo.environment) -> OhmUserMCPServer {
        func resolve(_ text: String) -> (text: String, isComplete: Bool) {
            guard text.contains("${") else { return (text, true) }
            var isComplete = true
            let resolved = text.replacing(/\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}/) { match in
                if let value = environment[String(match.1)] ?? match.2.map(String.init) { return value }
                isComplete = false
                return String(match.0)
            }
            return (resolved, isComplete)
        }
        func resolve(_ values: [String: String]) -> [String: String] {
            values.compactMapValues {
                let value = resolve($0)
                return value.isComplete ? value.text : nil
            }
        }
        var server = self
        switch transport {
        case .stdio(let command, let args, let env):
            server.transport = .stdio(
                command: resolve(command).text, args: args.map { resolve($0).text }, env: resolve(env))
        case .http(let url, let headers, let kind):
            server.transport = .http(url: resolve(url).text, headers: resolve(headers), kind: kind)
        }
        return server
    }
}
