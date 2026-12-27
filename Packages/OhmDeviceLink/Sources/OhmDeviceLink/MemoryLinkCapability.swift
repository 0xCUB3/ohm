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

public struct MemoryLinkCapability: LinkCapability {
    public static let capabilityID = "memory"
    public let id = capabilityID
    private let perform: @Sendable (MemoryLinkRequest, PeerContext) async throws -> Data

    public init(perform: @escaping @Sendable (MemoryLinkRequest, PeerContext) async throws -> Data) {
        self.perform = perform
    }

    public func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard peer.effectiveScope >= .approve, call.capability == id, call.payload.count <= 64 * 1024,
            let request = try? DeviceLinkCodec.decode(MemoryLinkRequest.self, from: call),
            request.action.method == call.method,
            let data = try? await perform(request, peer)
        else { return .failure(callID: call.callID, message: "Memory unavailable") }
        return LinkReply(callID: call.callID, payload: data)
    }
}

extension DeviceLinkClient {
    public func subscribeMemoryChanged() async -> AsyncStream<Void> {
        await mapEvents(capability: MemoryLinkCapability.capabilityID, bufferingPolicy: .bufferingNewest(1)) {
            $0.kind == "changed" ? () : nil
        }
    }

    public func memory<Response: Decodable & Sendable>(_ request: MemoryLinkRequest) async throws -> Response {
        try await call(MemoryLinkCapability.capabilityID, request.action.method, request)
    }
}
