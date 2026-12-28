import Foundation
import OhmCore
import OhmDeviceLink

/// Host capability serving remote Live Page streaming, interactive input, 2FA code handoff,
/// and per-thread remote agent surface discovery.
///
/// Requires `.approve` scope AND explicit host-local `allowsRemoteTakeover == true` on the peer.
/// Never broadcasts frames; all frame emissions go through `DeviceLinkHostServer.emitUnicastEvent`.
public final class TakeoverLinkCapability: LinkCapability, @unchecked Sendable {
    // MARK: - Static Variables

    private static let deniedMessage =
        "Remote Live Page is off for this device. Enable it in Ohm Settings → Devices on that Mac."

    // MARK: - Variables

    public let id = TakeoverWire.capabilityID

    private let onListSurfaces: @Sendable (RemoteAgentSurfacesRequest, PeerContext) async -> RemoteAgentSurfacesResponse
    private let onCloseSurface: @Sendable (RemoteCloseSurfaceRequest, PeerContext) async -> Bool
    private let onWatchPreviews: @Sendable (PreviewWatchRequest, PeerContext) async -> Bool
    private let onOpen: @Sendable (TakeoverOpenRequest, PeerContext) async throws -> TakeoverOpenResponse
    private let onUpdate: @Sendable (TakeoverUpdateRequest, PeerContext) async -> TakeoverUpdateResponse
    private let onSubmitCode: @Sendable (TakeoverSubmitCodeRequest, PeerContext) async -> TakeoverSubmitCodeResponse
    private let onStop: @Sendable (TakeoverStopRequest, PeerContext) async -> Bool

    // MARK: - Initializers

    public init(
        onListSurfaces:
            @escaping @Sendable (RemoteAgentSurfacesRequest, PeerContext) async ->
            RemoteAgentSurfacesResponse = { _, _ in RemoteAgentSurfacesResponse(surfaces: []) },
        onCloseSurface: @escaping @Sendable (RemoteCloseSurfaceRequest, PeerContext) async -> Bool = { _, _ in false },
        onWatchPreviews: @escaping @Sendable (PreviewWatchRequest, PeerContext) async -> Bool = { _, _ in false },
        onOpen: @escaping @Sendable (TakeoverOpenRequest, PeerContext) async throws -> TakeoverOpenResponse,
        onUpdate: @escaping @Sendable (TakeoverUpdateRequest, PeerContext) async -> TakeoverUpdateResponse,
        onSubmitCode: @escaping @Sendable (TakeoverSubmitCodeRequest, PeerContext) async -> TakeoverSubmitCodeResponse,
        onStop: @escaping @Sendable (TakeoverStopRequest, PeerContext) async -> Bool
    ) {
        self.onListSurfaces = onListSurfaces
        self.onCloseSurface = onCloseSurface
        self.onWatchPreviews = onWatchPreviews
        self.onOpen = onOpen
        self.onUpdate = onUpdate
        self.onSubmitCode = onSubmitCode
        self.onStop = onStop
    }

    // MARK: - Actions

    public func minimumScope(for method: String) -> DeviceLinkScope {
        .approve
    }

    public func serve(_ call: LinkCall, peer: PeerContext) async throws -> LinkReply {
        guard peer.allowsRemoteTakeover else {
            return .failure(callID: call.callID, message: Self.deniedMessage)
        }
        switch call.method {
        case "surfaces":
            let request = try DeviceLinkCodec.decode(RemoteAgentSurfacesRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, await onListSurfaces(request, peer))
        case "closeSurface":
            let request = try DeviceLinkCodec.decode(RemoteCloseSurfaceRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, await onCloseSurface(request, peer))
        case "watchPreviews":
            let request = try DeviceLinkCodec.decode(PreviewWatchRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, await onWatchPreviews(request, peer))
        case "open":
            let request = try DeviceLinkCodec.decode(TakeoverOpenRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, try await onOpen(request, peer))
        case "update":
            let request = try DeviceLinkCodec.decode(TakeoverUpdateRequest.self, from: call)
            return try DeviceLinkCodec.reply(call, await onUpdate(request, peer))
        case "submitCode":
            let request = try DeviceLinkCodec.decode(TakeoverSubmitCodeRequest.self, from: call)
            let response = await onSubmitCode(request, peer)
            return LinkReply(
                callID: call.callID, ok: response.accepted,
                payload: try DeviceLinkCodec.encode(response),
                errorMessage: response.accepted ? nil : response.errorMessage)
        case "stop":
            let request = try DeviceLinkCodec.decode(TakeoverStopRequest.self, from: call)
            return LinkReply(callID: call.callID, ok: await onStop(request, peer))
        default:
            return .failure(callID: call.callID, message: "Unknown takeover method '\(call.method)'")
        }
    }
}
