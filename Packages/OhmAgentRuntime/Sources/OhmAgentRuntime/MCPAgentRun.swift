import Foundation
import OhmCore

/// What `ohm exec` tells Ohm of its run. The tasks its agent gives away then belong to a chat in the same folder, which
/// may do no more than the run may.
public struct MCPAgentRun: Codable, Sendable, Hashable {
    // MARK: - Variables

    public let id: UUID
    public let title: String
    public let trustDialMode: TrustDialMode
    public let providerID: String
    public let modelID: String?
    public let effortID: String?
    public let folder: String?
    public let skillFolders: [String]

    // MARK: - Initializers

    public init(title: String, providerID: String, effortID: String?, request: HarnessRequest) {
        (id, self.title, trustDialMode) = (request.sessionID, title, request.policyContext.trustDialMode)
        (self.providerID, modelID, self.effortID) = (providerID, request.model, effortID)
        (folder, skillFolders) = (request.workingDirectory?.path, request.skillFolders.map(\.path))
    }

    /// The run `text` describes, as `argument` wrote it.
    init?(argument text: String) {
        guard let run = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)) else { return nil }
        self = run
    }

    // MARK: - Actions

    /// The run in one argument of `ohm mcp`, or one field of its greeting.
    public var argument: String { OhmJSON.string(OhmJSON.object(self)) }
}
