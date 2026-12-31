import OhmCore
import OhmDeviceLink

@MainActor
public protocol TakeoverHosting: AnyObject, Sendable {
    func listSurfaces(_ request: RemoteAgentSurfacesRequest, peer: PeerContext) async -> RemoteAgentSurfacesResponse
    func closeSurface(_ request: RemoteCloseSurfaceRequest, peer: PeerContext) async -> Bool
    func watchPreviews(_ request: PreviewWatchRequest, peer: PeerContext) async -> Bool
    func open(_ request: TakeoverOpenRequest, peer: PeerContext) async throws -> TakeoverOpenResponse
    func update(_ request: TakeoverUpdateRequest, peer: PeerContext) async -> TakeoverUpdateResponse
    func submitCode(_ request: TakeoverSubmitCodeRequest, peer: PeerContext) async -> TakeoverSubmitCodeResponse
    func stop(_ request: TakeoverStopRequest, peer: PeerContext) async -> Bool
}

/// Host capability serving remote Live Page streaming, interactive input, 2FA code handoff,
/// and per-thread remote agent surface discovery.
///
/// Requires `.approve` scope AND explicit host-local `allowsRemoteTakeover == true` on the peer.
public struct TakeoverLinkCapability: LinkCapability {
    // MARK: - Static Variables

    private static let deniedMessage =
        "Remote Live Page is off for this device. Enable it in Ohm Settings → Devices on that Mac."

    // MARK: - Variables

    public let id = TakeoverWire.capabilityID
    private weak var host: (any TakeoverHosting)?

    // MARK: - Initializers

    public init(host: any TakeoverHosting) { self.host = host }

    // MARK: - Actions

    public func minimumScope(for method: String) -> DeviceLinkScope { .approve }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard peer.allowsRemoteTakeover else { return .failure(callID: call.callID, message: Self.deniedMessage) }
        guard let host else { throw DeviceLinkError.transportClosed }
        func decode<T: Decodable>(_ type: T.Type) throws -> T { try DeviceLinkCodec.decode(type, from: call) }
        switch call.method {
        case "surfaces":
            return try DeviceLinkCodec.reply(
                call, await host.listSurfaces(try decode(RemoteAgentSurfacesRequest.self), peer: peer))
        case "closeSurface":
            return try DeviceLinkCodec.reply(
                call, await host.closeSurface(try decode(RemoteCloseSurfaceRequest.self), peer: peer))
        case "watchPreviews":
            return try DeviceLinkCodec.reply(
                call, await host.watchPreviews(try decode(PreviewWatchRequest.self), peer: peer))
        case "open":
            return try DeviceLinkCodec.reply(call, await host.open(try decode(TakeoverOpenRequest.self), peer: peer))
        case "update":
            return try DeviceLinkCodec.reply(
                call, await host.update(try decode(TakeoverUpdateRequest.self), peer: peer))
        case "submitCode":
            let response = await host.submitCode(try decode(TakeoverSubmitCodeRequest.self), peer: peer)
            return LinkReply(
                callID: call.callID, ok: response.accepted,
                payload: try DeviceLinkCodec.encode(response),
                errorMessage: response.accepted ? nil : response.errorMessage)
        case "stop":
            return LinkReply(
                callID: call.callID, ok: await host.stop(try decode(TakeoverStopRequest.self), peer: peer))
        default:
            return .failure(callID: call.callID, message: "Unknown takeover method '\(call.method)'")
        }
    }
}
