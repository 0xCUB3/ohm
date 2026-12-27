import Foundation
import OhmCore

/// The client names one Space, never a list of authorized owners. The serving
/// Mac computes the visible owners again for every request.
public struct MemoryLinkRequest: Codable, Sendable, Equatable {
    public enum Action: Codable, Sendable, Equatable {
        case summary
        case blocks(query: String, shared: Bool?)
        case remember(text: String, shared: Bool)
        case forget(id: String)
        case undo(transaction: String)
        case approve(id: String, digest: String)
        case reject(id: String, digest: String)
        case setProactive(Bool)

        var method: String {
            switch self {
            case .summary: "summary"
            case .blocks: "blocks"
            case .remember: "remember"
            case .forget: "forget"
            case .undo: "undo"
            case .approve: "approve"
            case .reject: "reject"
            case .setProactive: "setProactive"
            }
        }

        public var isRead: Bool {
            switch self {
            case .summary, .blocks: true
            default: false
            }
        }
    }

    public let spaceID: UUID?
    public let action: Action

    public init(spaceID: UUID?, action: Action) {
        self.spaceID = spaceID
        self.action = action
    }
}

/// Structured management shares the memory capability and its approval gate. The host resolves
/// both the current owner of a note and the destination Space, never a client-supplied owner list.
public struct MemoryManagementRequest: Codable, Sendable, Equatable {
    public enum Action: Codable, Sendable, Equatable {
        case managedNotes
        case edit(id: String, text: String, category: String)
        case pin(id: String, enabled: Bool)
        case lock(id: String, enabled: Bool)
        case mute(id: String, enabled: Bool)
        case setScope(id: String, shared: Bool)
        case recentChanges
        case undoChange(id: UUID)
        case learningOptions
        case configure(Data)

        var method: String {
            switch self {
            case .managedNotes: "managedNotes"
            case .edit: "edit"
            case .pin: "pin"
            case .lock: "lock"
            case .mute: "mute"
            case .setScope: "setScope"
            case .recentChanges: "recentChanges"
            case .undoChange: "undoChange"
            case .learningOptions: "learningOptions"
            case .configure: "configure"
            }
        }

        public var isRead: Bool {
            switch self {
            case .managedNotes, .recentChanges, .learningOptions: true
            default: false
            }
        }
    }

    public let spaceID: UUID?
    public let action: Action

    public init(spaceID: UUID?, action: Action) {
        self.spaceID = spaceID
        self.action = action
    }
}

public struct MemoryLinkCapability: LinkCapability {
    public static let capabilityID = "memory"
    public let id = capabilityID
    private let perform: @Sendable (MemoryLinkRequest, PeerContext) async throws -> Data

    private let manage: (@Sendable (MemoryManagementRequest, PeerContext) async throws -> Data)?

    public init(
        perform: @escaping @Sendable (MemoryLinkRequest, PeerContext) async throws -> Data,
        manage: (@Sendable (MemoryManagementRequest, PeerContext) async throws -> Data)? = nil
    ) {
        self.perform = perform
        self.manage = manage
    }

    public func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        let denied = LinkReply.failure(callID: call.callID, message: "Memory unavailable")
        guard peer.effectiveScope >= .approve, call.capability == id, call.payload.count <= 64 * 1024
        else { return denied }
        let data: Data?
        if let request = try? DeviceLinkCodec.decode(MemoryLinkRequest.self, from: call),
            request.action.method == call.method
        {
            data = try? await perform(request, peer)
        } else if let manage, let request = try? DeviceLinkCodec.decode(MemoryManagementRequest.self, from: call),
            request.action.method == call.method
        {
            data = try? await manage(request, peer)
        } else {
            return denied
        }
        guard let data else { return denied }
        return LinkReply(callID: call.callID, payload: data)
    }
}

extension DeviceLinkClient {
    public func manageMemory<Response: Decodable & Sendable>(_ request: MemoryManagementRequest) async throws
        -> Response
    {
        try await call(MemoryLinkCapability.capabilityID, request.action.method, request)
    }

    public func subscribeMemoryChanged() async -> AsyncStream<Void> {
        await mapEvents(capability: MemoryLinkCapability.capabilityID, bufferingPolicy: .bufferingNewest(1)) {
            $0.kind == "changed" ? () : nil
        }
    }

    public func memory<Response: Decodable & Sendable>(_ request: MemoryLinkRequest) async throws -> Response {
        try await call(MemoryLinkCapability.capabilityID, request.action.method, request)
    }
}
